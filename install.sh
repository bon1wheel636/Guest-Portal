#!/usr/bin/env bash
# Guest Portal Proxmox installer bootstrap.
# No git is required on the Proxmox host.
#
#   curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/install.sh | bash
#
# Or download, verify, then run:
#   curl -fsSLO https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/install.sh
#   echo "<sha256>  install.sh" | sha256sum -c -
#   bash install.sh
#
# The bootstrap downloads one pinned release tarball, checks its SHA-256,
# then runs the extracted setup.sh. It does not re-exec itself.

# The brace group is parsed completely before any command runs, so
# curl | bash cannot execute unread script text or later terminal input.
{
set -euo pipefail
unset BASH_ENV ENV
PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077

# Pinned release. Update the URL and SHA-256 together when the tarball changes.
GP_RELEASE_TAG="v1.5.0"
GP_TARBALL_URL="https://github.com/bon1wheel636/guest-portal/releases/download/${GP_RELEASE_TAG}/guest-portal-${GP_RELEASE_TAG}.tar.gz"
GP_TARBALL_SHA256="5cbc0d315d58f63f14b05ad4c054202691dcd754e4b3f3d6240399dfe6d74547"

gp_workdir=""

# Tests may point at a local fixture tarball. Production refuses that path
# unless the test flag is set. The flag alone does not change the pin.
if [[ -n "${GP_INSTALL_TARBALL:-}" || -n "${GP_INSTALL_TARBALL_SHA256:-}" ]]; then
  if [[ "${GUEST_PORTAL_INSTALL_TEST:-}" != "1" ]]; then
    echo "Refusing GP_INSTALL_TARBALL without GUEST_PORTAL_INSTALL_TEST=1." >&2
    exit 1
  fi
  if [[ -z "${GP_INSTALL_TARBALL:-}" || -z "${GP_INSTALL_TARBALL_SHA256:-}" ]]; then
    echo "Refusing a test tarball without both GP_INSTALL_TARBALL and GP_INSTALL_TARBALL_SHA256." >&2
    exit 1
  fi
  case "${GP_INSTALL_TARBALL}" in
    /*) ;;
    *)
      echo "Refusing GP_INSTALL_TARBALL: the test fixture must be an absolute path." >&2
      exit 1
      ;;
  esac
  if [[ ! -f "${GP_INSTALL_TARBALL}" || -L "${GP_INSTALL_TARBALL}" ]]; then
    echo "Refusing GP_INSTALL_TARBALL: the test fixture is not a regular file." >&2
    exit 1
  fi
  GP_TARBALL_URL=""
  GP_TARBALL_SHA256="${GP_INSTALL_TARBALL_SHA256}"
fi

if [[ ! "${GP_TARBALL_SHA256}" =~ ^[0-9a-f]{64}$ ]]; then
  echo "Error: the pinned release SHA-256 is missing. Refusing to download." >&2
  exit 1
fi

if [[ -n "${GP_TARBALL_URL}" && ! -x /usr/bin/curl && ! -x /bin/curl ]]; then
  echo "Error: curl is required on the Proxmox host." >&2
  exit 1
fi

gp_workdir="$(/usr/bin/mktemp -d /tmp/guest-portal-install.XXXXXXXX)"
/bin/chmod 700 "${gp_workdir}"
trap 'if [[ -n "${gp_workdir}" && -d "${gp_workdir}" && ! -L "${gp_workdir}" ]]; then /bin/rm -rf -- "${gp_workdir}"; fi; gp_workdir=""' EXIT
trap 'if [[ -n "${gp_workdir}" && -d "${gp_workdir}" && ! -L "${gp_workdir}" ]]; then /bin/rm -rf -- "${gp_workdir}"; fi; gp_workdir=""; exit 130' INT
trap 'if [[ -n "${gp_workdir}" && -d "${gp_workdir}" && ! -L "${gp_workdir}" ]]; then /bin/rm -rf -- "${gp_workdir}"; fi; gp_workdir=""; exit 143' TERM

gp_tarball="${gp_workdir}/release.tar.gz"
if [[ -n "${GP_INSTALL_TARBALL:-}" && "${GUEST_PORTAL_INSTALL_TEST:-}" == "1" ]]; then
  /bin/cp -- "${GP_INSTALL_TARBALL}" "${gp_tarball}"
elif [[ -x /usr/bin/curl ]]; then
  /usr/bin/curl -fsSL "${GP_TARBALL_URL}" -o "${gp_tarball}"
else
  /bin/curl -fsSL "${GP_TARBALL_URL}" -o "${gp_tarball}"
fi

gp_hash_line="$(/usr/bin/sha256sum -- "${gp_tarball}")"
gp_got_hash="${gp_hash_line%% *}"
if [[ "${gp_got_hash}" != "${GP_TARBALL_SHA256}" ]]; then
  echo "Error: release tarball SHA-256 does not match the pinned hash. Refusing to extract." >&2
  exit 1
fi

# List members only after the hash matches. Refuse absolute paths and "..".
gp_member=""
while IFS= read -r gp_member || [[ -n "${gp_member}" ]]; do
  [[ -n "${gp_member}" ]] || continue
  case "${gp_member}" in
    /*|../*|*/../*|*/..)
      echo "Error: release tarball contains an unsafe path. Refusing to extract." >&2
      exit 1
      ;;
  esac
done < <(/bin/tar -tzf "${gp_tarball}")

/bin/mkdir -m 700 "${gp_workdir}/src"
/bin/tar -xzf "${gp_tarball}" -C "${gp_workdir}/src" --no-same-owner

gp_setup=""
if [[ -f "${gp_workdir}/src/setup.sh" && ! -L "${gp_workdir}/src/setup.sh" ]]; then
  gp_setup="${gp_workdir}/src/setup.sh"
else
  for gp_candidate in "${gp_workdir}/src"/*/setup.sh; do
    if [[ -f "${gp_candidate}" && ! -L "${gp_candidate}" ]]; then
      if [[ -n "${gp_setup}" ]]; then
        echo "Error: release tarball contains more than one setup.sh. Refusing to run it." >&2
        exit 1
      fi
      gp_setup="${gp_candidate}"
    fi
  done
fi
if [[ -z "${gp_setup}" ]]; then
  echo "Error: release tarball does not contain setup.sh." >&2
  exit 1
fi

# setup.sh reads prompts from /dev/tty. stdin is closed so leftover pipe
# bytes, including unread curl | bash input, cannot become answers.
# env -i drops BASH_ENV, ENV, and exported functions.
gp_rc=0
/usr/bin/env -i \
  PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  HOME="${HOME:-/root}" \
  TERM="${TERM:-dumb}" \
  /bin/bash --noprofile --norc "${gp_setup}" "$@" </dev/null || gp_rc=$?

if [[ -n "${gp_workdir}" && -d "${gp_workdir}" && ! -L "${gp_workdir}" ]]; then
  /bin/rm -rf -- "${gp_workdir}"
fi
gp_workdir=""
trap - EXIT INT TERM
exit "${gp_rc}"
}
