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
#
# The caller environment is assumed trusted. A root shell that already sets
# BASH_ENV can run code before this script starts. The unset, absolute paths,
# and builtins below are defense-in-depth only. An imported function named
# builtin can stop the unset loop from converging; the loop then stops after
# a fixed number of names and exits nonzero.

# Drop imported functions and aliases before any other command. Readonly
# functions cannot be removed; that case is outside this script's control.
gp_fn=""
gp_clear_n=0
gp_clear_max=4096
while IFS= builtin read -r gp_fn; do
  gp_clear_n=$((gp_clear_n + 1))
  if (( gp_clear_n > gp_clear_max )); then
    /usr/bin/printf '%s\n' "Error: imported functions could not be cleared. Refusing to continue." >&2
    builtin exit 1
    # Reached only when an imported builtin function swallowed the exit.
    # shellcheck disable=SC2317
    /bin/kill -TERM "$$"
  fi
  [[ -n "${gp_fn}" ]] || continue
  builtin unset -f "${gp_fn}" 2>/dev/null || true
done < <(builtin compgen -A function)
\unalias -a 2>/dev/null || true

# The brace group is parsed completely before any command runs, so
# curl | bash cannot execute unread script text or later terminal input.
{
builtin set -euo pipefail
builtin unset BASH_ENV ENV
PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077

# Keep proxy settings only when they match the same character check setup.sh uses.
# Invalid values are dropped before curl runs, and they are not passed to setup.
gp_setup_env=(
  PATH=/usr/sbin:/usr/bin:/sbin:/bin
  HOME="${HOME:-/root}"
  TERM="${TERM:-dumb}"
)
gp_proxy_re='^[][A-Za-z0-9._:/@%,+-]+$'
for gp_proxy in HTTPS_PROXY HTTP_PROXY NO_PROXY https_proxy http_proxy no_proxy; do
  if [[ -n "${!gp_proxy+x}" ]]; then
    gp_proxy_val="${!gp_proxy}"
    if [[ "${gp_proxy_val}" != *[$'\001'-$'\037'$'\177']* ]] \
      && [[ "${gp_proxy_val}" =~ ${gp_proxy_re} ]]; then
      gp_setup_env+=("${gp_proxy}=${gp_proxy_val}")
    else
      builtin printf '%s\n' "Warning: ignoring ${gp_proxy}; the value is not a plain proxy setting." >&2
      builtin unset "${gp_proxy}"
    fi
  fi
done

# Pinned release asset. Update the URL and SHA-256 together when the tarball changes.
# The release must upload this exact file, built by scripts/build-release-tarball.sh.
GP_RELEASE_TAG="v1.5.0"
GP_TARBALL_URL="https://github.com/bon1wheel636/Guest-Portal/releases/download/${GP_RELEASE_TAG}/Guest-Portal-${GP_RELEASE_TAG}.tar.gz"
GP_TARBALL_SHA256="ad43420f1d95134f60fc7b98f4c54dd843c92540fd6b2aa9761e8841f3027d66"

gp_workdir=""

# Tests may point at a local fixture tarball. Production refuses that path
# unless the test flag is set. The flag alone does not change the pin.
if [[ -n "${GP_INSTALL_TARBALL:-}" || -n "${GP_INSTALL_TARBALL_SHA256:-}" ]]; then
  if [[ "${GUEST_PORTAL_INSTALL_TEST:-}" != "1" ]]; then
    builtin printf '%s\n' "Refusing GP_INSTALL_TARBALL without GUEST_PORTAL_INSTALL_TEST=1." >&2
    builtin exit 1
  fi
  if [[ -z "${GP_INSTALL_TARBALL:-}" || -z "${GP_INSTALL_TARBALL_SHA256:-}" ]]; then
    builtin printf '%s\n' "Refusing a test tarball without both GP_INSTALL_TARBALL and GP_INSTALL_TARBALL_SHA256." >&2
    builtin exit 1
  fi
  case "${GP_INSTALL_TARBALL}" in
    /*) ;;
    *)
      builtin printf '%s\n' "Refusing GP_INSTALL_TARBALL: the test fixture must be an absolute path." >&2
      builtin exit 1
      ;;
  esac
  if [[ ! -f "${GP_INSTALL_TARBALL}" || -L "${GP_INSTALL_TARBALL}" ]]; then
    builtin printf '%s\n' "Refusing GP_INSTALL_TARBALL: the test fixture is not a regular file." >&2
    builtin exit 1
  fi
  GP_TARBALL_URL=""
  GP_TARBALL_SHA256="${GP_INSTALL_TARBALL_SHA256}"
fi

if [[ ! "${GP_TARBALL_SHA256}" =~ ^[0-9a-f]{64}$ ]]; then
  builtin printf '%s\n' "Error: the pinned release SHA-256 is missing. Refusing to download." >&2
  builtin exit 1
fi

if [[ -n "${GP_TARBALL_URL}" && ! -x /usr/bin/curl ]]; then
  builtin printf '%s\n' "Error: curl is required on the Proxmox host." >&2
  builtin exit 1
fi

# Install cleanup before mktemp. The directory is visible as soon as it is
# created, and a signal in that gap must not leave it behind.
trap 'if [[ -n "${gp_workdir}" && -d "${gp_workdir}" && ! -L "${gp_workdir}" ]]; then /usr/bin/rm -rf -- "${gp_workdir}"; fi; gp_workdir=""' EXIT
trap 'if [[ -n "${gp_workdir}" && -d "${gp_workdir}" && ! -L "${gp_workdir}" ]]; then /usr/bin/rm -rf -- "${gp_workdir}"; fi; gp_workdir=""; builtin exit 130' INT
trap 'if [[ -n "${gp_workdir}" && -d "${gp_workdir}" && ! -L "${gp_workdir}" ]]; then /usr/bin/rm -rf -- "${gp_workdir}"; fi; gp_workdir=""; builtin exit 143' TERM
gp_workdir="$(/usr/bin/mktemp -d /tmp/guest-portal-install.XXXXXXXX)"
/usr/bin/chmod 700 "${gp_workdir}"

gp_tarball="${gp_workdir}/release.tar.gz"
if [[ -n "${GP_INSTALL_TARBALL:-}" && "${GUEST_PORTAL_INSTALL_TEST:-}" == "1" ]]; then
  /usr/bin/cp -- "${GP_INSTALL_TARBALL}" "${gp_tarball}"
else
  /usr/bin/curl -fsSL "${GP_TARBALL_URL}" -o "${gp_tarball}"
fi

gp_hash_line="$(/usr/bin/sha256sum -- "${gp_tarball}")"
gp_got_hash="${gp_hash_line%% *}"
# Setup runs only inside the matching branch. A refusal cannot fall through
# to the launch, even if exit does not stop the shell.
if [[ "${gp_got_hash}" == "${GP_TARBALL_SHA256}" ]]; then
  # List members only after the hash matches. Refuse absolute paths and "..".
  # The scan stops after a fixed number of members.
  gp_member=""
  gp_members=0
  gp_member_max=4096
  /usr/bin/tar -tzf "${gp_tarball}" > "${gp_workdir}/members.txt"
  while IFS= builtin read -r gp_member || [[ -n "${gp_member}" ]]; do
    gp_members=$((gp_members + 1))
    if (( gp_members > gp_member_max )); then
      builtin printf '%s\n' "Error: release tarball lists too many members. Refusing to extract." >&2
      builtin exit 1
    fi
    [[ -n "${gp_member}" ]] || continue
    case "${gp_member}" in
      /*|..|../*|*/../*|*/..)
        builtin printf '%s\n' "Error: release tarball contains an unsafe path. Refusing to extract." >&2
        builtin exit 1
        ;;
    esac
  done < "${gp_workdir}/members.txt"

  /usr/bin/mkdir -m 700 "${gp_workdir}/src"
  /usr/bin/tar -xzf "${gp_tarball}" -C "${gp_workdir}/src" --no-same-owner

  gp_setup=""
  if [[ -f "${gp_workdir}/src/setup.sh" && ! -L "${gp_workdir}/src/setup.sh" ]]; then
    gp_setup="${gp_workdir}/src/setup.sh"
  else
    for gp_candidate in "${gp_workdir}/src"/*/setup.sh; do
      if [[ -f "${gp_candidate}" && ! -L "${gp_candidate}" ]]; then
        if [[ -n "${gp_setup}" ]]; then
          builtin printf '%s\n' "Error: release tarball contains more than one setup.sh. Refusing to run it." >&2
          builtin exit 1
        fi
        gp_setup="${gp_candidate}"
      fi
    done
  fi
  if [[ -z "${gp_setup}" ]]; then
    builtin printf '%s\n' "Error: release tarball does not contain setup.sh." >&2
    builtin exit 1
  fi

  # setup.sh reads prompts from /dev/tty. stdin is closed so leftover pipe
  # bytes, including unread curl | bash input, cannot become answers.
  # env -i drops BASH_ENV, ENV, and exported functions.
  gp_rc=0
  /usr/bin/env -i "${gp_setup_env[@]}" \
    /usr/bin/bash --noprofile --norc "${gp_setup}" "$@" </dev/null || gp_rc=$?

  if [[ -n "${gp_workdir}" && -d "${gp_workdir}" && ! -L "${gp_workdir}" ]]; then
    /usr/bin/rm -rf -- "${gp_workdir}"
  fi
  gp_workdir=""
  trap - EXIT INT TERM
  builtin exit "${gp_rc}"
else
  builtin printf '%s\n' "Error: release tarball SHA-256 does not match the pinned hash. Refusing to extract." >&2
  builtin exit 1
fi
}
