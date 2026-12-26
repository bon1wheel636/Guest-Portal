#!/usr/bin/env bash
# Guest Portal Proxmox installer bootstrap
# No git required on the Proxmox host.
#
#   curl -fsSLO https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/install.sh
#   echo "<sha256>  install.sh" | sha256sum -c -
#   bash install.sh
#
# Pin a commit or another tag:
#   GUEST_PORTAL_BRANCH=v1.5.0 bash install.sh

set -euo pipefail

REPO="${GUEST_PORTAL_REPO:-bon1wheel636/guest-portal}"
BRANCH="${GUEST_PORTAL_BRANCH:-v1.5.0}"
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

if ! command -v sha256sum >/dev/null 2>&1; then
  echo "Error: sha256sum is required on the Proxmox host." >&2
  exit 1
fi

workdir="$(mktemp -d)"
cleanup() { rm -rf "$workdir"; }
trap cleanup EXIT

if ! curl -fsSL "${RAW_BASE}/MANIFEST.md" -o "${workdir}/MANIFEST.md"; then
  echo "Error: could not download MANIFEST.md for ${BRANCH}." >&2
  exit 1
fi
if ! curl -fsSL "${RAW_BASE}/setup.sh" -o "${workdir}/setup.sh"; then
  echo "Error: could not download setup.sh for ${BRANCH}." >&2
  exit 1
fi

# The MANIFEST row is literal markdown; the backticks are not shell expansions.
# shellcheck disable=SC2016
expected="$(sed -n 's/^| `setup.sh` | [0-9][0-9]* | `\([0-9a-f]\{64\}\)` |$/\1/p' "${workdir}/MANIFEST.md" | head -n 1)"
if [[ ! "$expected" =~ ^[0-9a-f]{64}$ ]]; then
  echo "Error: MANIFEST.md does not list a SHA-256 for setup.sh." >&2
  exit 1
fi

actual="$(sha256sum "${workdir}/setup.sh" | awk '{print $1}')"
if [[ "$actual" != "$expected" ]]; then
  echo "Error: setup.sh SHA-256 does not match MANIFEST.md. Refusing to run it." >&2
  exit 1
fi

bash "${workdir}/setup.sh" "$@"
