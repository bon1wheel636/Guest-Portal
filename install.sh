#!/usr/bin/env bash
# Guest Portal Proxmox installer bootstrap
# No git required on the Proxmox host.
#
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/main/install.sh)"
#
# Pin a branch or fork:
#   GUEST_PORTAL_BRANCH=main bash -c "$(curl -fsSL .../install.sh)"
#
# setup.sh sources scripts/lib/readout.sh. This bootstrap downloads both
# files into a temporary directory so the helper is present even when git
# is not installed on the host.

set -euo pipefail

REPO="${GUEST_PORTAL_REPO:-bon1wheel636/guest-portal}"
BRANCH="${GUEST_PORTAL_BRANCH:-main}"
RAW_BASE="https://raw.githubusercontent.com/${REPO}/${BRANCH}"

if [[ "${1:-}" == "--branch" && -n "${2:-}" ]]; then
  BRANCH="$2"
  RAW_BASE="https://raw.githubusercontent.com/${REPO}/${BRANCH}"
  shift 2
fi

if ! command -v curl >/dev/null 2>&1; then
  echo "Error: curl is required on the Proxmox host." >&2
  exit 1
fi

WORKDIR="$(mktemp -d)"
cleanup() {
  rm -rf "$WORKDIR"
}
trap cleanup EXIT

mkdir -p "${WORKDIR}/scripts/lib"
curl -fsSL "${RAW_BASE}/setup.sh" -o "${WORKDIR}/setup.sh"
curl -fsSL "${RAW_BASE}/scripts/lib/readout.sh" -o "${WORKDIR}/scripts/lib/readout.sh"

bash "${WORKDIR}/setup.sh" "$@"
