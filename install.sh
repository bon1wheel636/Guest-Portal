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

# Inherited markers are not proof of a clean re-exec. The child ignores them.
# The body lives in functions, and main runs only on the last line, so bash
# has parsed the whole file before anything executes. That keeps curl | bash
# from treating unread script text, or later terminal input, as commands.

gp_env_allows_clean() {
  local name
  [[ -z "${BASH_ENV:-}" && -z "${ENV:-}" ]] || return 1
  [[ -z "$_gp_funcs_in" ]] || return 1
  while IFS= read -r name; do
    case "$name" in
      PATH|HOME|TERM|LANG|USER|PWD|SHLVL|_|OLDPWD|SHELLOPTS|BASHOPTS) ;;
      GUEST_PORTAL_REPO|GUEST_PORTAL_BRANCH|GUEST_PORTAL_RAW_BASE) ;;
      GUEST_PORTAL_INSTALL_TEST|GUEST_PORTAL_TEST_DIR|NO_COLOR) ;;
      HTTPS_PROXY|HTTP_PROXY|NO_PROXY|https_proxy|http_proxy|no_proxy) ;;
      *) return 1 ;;
    esac
  done < <(compgen -e)
}

gp_build_clean_env() {
  _gp_env=(
    PATH=/usr/sbin:/usr/bin:/sbin:/bin
    HOME="${HOME:-/root}"
    TERM="${TERM:-dumb}"
    LANG="${LANG:-C.UTF-8}"
    USER="${USER:-root}"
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
}

# Only the parent removes the temp directory it created. The path stays in
# this variable. It is not exported and it is not passed to the child.
gp_cleanup_install_dir() {
  if [[ -n "${_gp_dir}" && -d "${_gp_dir}" && ! -L "${_gp_dir}" ]]; then
    /bin/rm -rf -- "${_gp_dir}"
  fi
  _gp_dir=""
}

# Run the clean child in the foreground. stdin, stdout, and stderr stay
# inherited, so a terminal or piped answers still reach setup.sh. The child
# is not started with & and this shell does not exec, so the parent can
# remove its own temp directory and return the child's status.
gp_run_clean_child() {
  local script="$1"
  local rc=0
  shift
  gp_build_clean_env
  /usr/bin/env -i "${_gp_env[@]}" /bin/bash --noprofile --norc "$script" "$@" || rc=$?
  return "$rc"
}


main() {
  local _gp_rc=0
  unset GP_INSTALLER_CLEAN GP_INSTALL_COPY GP_INSTALL_NONCE GP_INSTALL_DIR
  # Functions defined by this script are not imported functions. Anything
  # else in declare -F came from the caller or from BASH_ENV.
  _gp_funcs_in=""
  while IFS= read -r _gp_decl; do
    _gp_fn="${_gp_decl##* }"
    case "$_gp_fn" in
      gp_env_allows_clean|gp_build_clean_env|gp_cleanup_install_dir|gp_run_clean_child|main) ;;
      *) _gp_funcs_in="$_gp_decl"; break ;;
    esac
  done < <(declare -F)
  _gp_dir=""
  _gp_script_from_stdin=0

  # A clean process is one whose exported environment is only the allowlist,
  # with no BASH_ENV, no ENV, and no imported functions. The env -i child
  # sees that environment, so this check is idempotent.
  if ! gp_env_allows_clean; then
    trap 'gp_cleanup_install_dir' EXIT
    trap 'gp_cleanup_install_dir; exit 130' INT
    trap 'gp_cleanup_install_dir; exit 143' TERM

    # bash -c "$(curl ...)" has no script file, so copy the -c text and run that.
    if [[ -n "${BASH_EXECUTION_STRING:-}" ]]; then
      _gp_dir="$(/usr/bin/mktemp -d /tmp/guest-portal-install.XXXXXXXX)"
      /bin/chmod 700 "$_gp_dir"
      printf '%s\n' "$BASH_EXECUTION_STRING" > "${_gp_dir}/install.sh"
      /bin/chmod 700 "${_gp_dir}/install.sh"
      # Run the copy by name from inside the temp directory so the directory
      # path is not placed on the child's argument list.
      _gp_prev_pwd="$PWD"
      cd "$_gp_dir" || exit 1
      gp_run_clean_child install.sh "$@" || _gp_rc=$?
      cd "$_gp_prev_pwd" || true
      gp_cleanup_install_dir
      trap - EXIT INT TERM
      exit "$_gp_rc"
    fi

    _gp_src="${BASH_SOURCE[0]:-}"
    case "$_gp_src" in
      ""|/dev/fd/*|/proc/*/fd/*|/dev/stdin) _gp_script_from_stdin=1 ;;
    esac
    if [[ "$_gp_script_from_stdin" -eq 0 && -n "$_gp_src" && -f "$_gp_src" ]]; then
      gp_run_clean_child "$_gp_src" "$@" || _gp_rc=$?
      trap - EXIT INT TERM
      exit "$_gp_rc"
    fi

    # bash -s has already parsed the whole file, because main runs last.
    # There is no script file to re-exec, and stdin must stay the pipe until
    # that parse is done. Drop imported functions and continue. Do not
    # redirect this shell's stdin.
    if [[ -n "$_gp_funcs_in" ]]; then
      while IFS= read -r _gp_fn; do
        [[ -n "$_gp_fn" ]] || continue
        unset -f "$_gp_fn" 2>/dev/null || true
      done < <(builtin declare -F | while IFS= read -r _gp_decl; do printf '%s\n' "${_gp_decl##* }"; done)
    fi
    trap - EXIT INT TERM
  fi

  # bash -s has no script file. Remember that before setup.sh runs, even when
  # the environment was already clean and no re-exec happened.
  if [[ -z "${BASH_EXECUTION_STRING:-}" ]]; then
    case "${BASH_SOURCE[0]:-}" in
      ""|/dev/fd/*|/proc/*/fd/*|/dev/stdin) _gp_script_from_stdin=1 ;;
    esac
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

  if [[ "${_gp_script_from_stdin:-0}" -eq 1 ]]; then
    # The pipe already supplied this script. setup.sh must not read leftover
    # pipe bytes as answers. Prompts open /dev/tty themselves when it works.
    /bin/bash "${WORKDIR}/setup.sh" "$@" </dev/null
  else
    /bin/bash "${WORKDIR}/setup.sh" "$@"
  fi
}

main "$@"
