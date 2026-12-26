#!/usr/bin/env bash
# Guest Portal LXC Setup Script
# https://github.com/bon1wheel636/guest-portal
#
# Run this from a clean root shell. Do not export BASH_ENV or ENV.

# Re-exec once with a minimal environment so BASH_ENV, imported functions,
# and an inherited PATH cannot run ahead of helper loading.
if [[ -z "${GP_INSTALLER_CLEAN:-}" ]]; then
  _gp_src="${BASH_SOURCE[0]:-}"
  if [[ -n "$_gp_src" && -f "$_gp_src" ]]; then
    case "$_gp_src" in
      /dev/fd/*|/proc/*/fd/*|/dev/stdin) ;;
      *)
        _gp_env=(
          PATH=/usr/sbin:/usr/bin:/sbin:/bin
          HOME="${HOME:-/root}"
          TERM="${TERM:-dumb}"
          LANG="${LANG:-C.UTF-8}"
          USER="${USER:-root}"
          GP_INSTALLER_CLEAN=1
        )
        [[ -n "${GUEST_PORTAL_BOOTSTRAP_REF+x}" ]] && _gp_env+=("GUEST_PORTAL_BOOTSTRAP_REF=${GUEST_PORTAL_BOOTSTRAP_REF}")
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
# Drop functions imported from the environment before this script defines its own.
if [[ -n "${GP_INSTALLER_CLEAN:-}" ]]; then
  :
else
  while IFS= read -r _gp_fn; do
    [[ -n "$_gp_fn" ]] || continue
    unset -f "$_gp_fn" 2>/dev/null || true
  done < <(builtin declare -F | while IFS= read -r _gp_decl; do printf '%s\n' "${_gp_decl##* }"; done)
fi
unset -f source command builtin 2>/dev/null || true

set -euo pipefail

# ─── Colors & Formatting ───────────────────────────────────────────────────

YW="\033[33m"
BL="\033[36m"
RD="\033[01;31m"
GN="\033[1;92m"
DGN="\033[32m"
BGN="\033[4;92m"
CL="\033[m"
BOLD="\033[1m"
TAB="  "
CM="${TAB}✔️${TAB}"
CROSS="${TAB}✖${TAB}"
INFO="${TAB}💡${TAB}"
CONTAINERID="${TAB}🆔${TAB}"
GATEWAY="${TAB}🌐${TAB}"
CREATING="${TAB}🚀${TAB}"
# Icon prefix kept with the other status labels. Current prompts do not print it.
# shellcheck disable=SC2034
STORAGE="${TAB}📸${TAB}"
PROXY="${TAB}🔒${TAB}"

msg_error() { printf '\r%b' "${CROSS}${RD}"; printf '%s' "${1}"; printf '%b\n' "${CL}" >&2; }

# Open /dev/tty only in a subshell, so a failed open cannot replace this
# script's stdin. Prompts read the terminal only after that open succeeds.
gp_tty_can_open() {
  ( exec 3</dev/tty ) 2>/dev/null
}

# Read one interactive answer into the named variable.
# A terminal stdin is read directly. Otherwise a piped answer is read from
# stdin when one is present. Leftover script bytes are not used: if stdin is
# at EOF, the prompt reads /dev/tty when that device opens, and otherwise
# warns and returns 1 so the caller can take the non-interactive path.
gp_read_reply() {
  local __gp_var="$1"
  local __gp_silent="${2:-0}"
  local __gp_prompt="${3:-}"
  local __gp_line=""

  if [[ -t 0 ]]; then
    if [[ "$__gp_silent" == 1 ]]; then
      IFS= read -r -s -p "$__gp_prompt" __gp_line || __gp_line=""
    else
      IFS= read -r -p "$__gp_prompt" __gp_line || __gp_line=""
    fi
  elif IFS= read -r __gp_line; then
    # A piped answer. An exhausted pipe or /dev/null returns immediately.
    :
  elif gp_tty_can_open; then
    if [[ "$__gp_silent" == 1 ]]; then
      IFS= read -r -s -p "$__gp_prompt" __gp_line </dev/tty || __gp_line=""
    else
      IFS= read -r -p "$__gp_prompt" __gp_line </dev/tty || __gp_line=""
    fi
  else
    echo "No terminal is available for prompts. Continuing with the non-interactive path." >&2
    printf -v "$__gp_var" '%s' ""
    return 1
  fi
  printf -v "$__gp_var" '%s' "$__gp_line"
}

# NAS paths and share names are written to fstab and passed into shells.
# Newlines and other control characters would split those records.
nas_value_is_safe() {
  local value="$1"
  [[ -n "$value" ]] || return 1
  if [[ "$value" =~ [[:cntrl:]] ]]; then
    return 1
  fi
  # fstab fields are whitespace-separated. Spaces, tabs, and # would split or comment the record.
  if [[ "$value" == *[[:space:]]* || "$value" == *'#'* ]]; then
    return 1
  fi
  return 0
}

smb_password_is_safe() {
  local value="$1"
  [[ "$value" != *$'\n'* && "$value" != *$'\r'* ]] || return 1
  if [[ "$value" =~ [[:cntrl:]] ]]; then
    return 1
  fi
  return 0
}

require_safe_nas_value() {
  local label="$1"
  local value="$2"
  if ! nas_value_is_safe "$value"; then
    msg_error "${label} contains a space, newline, control character, or fstab metacharacter."
    return 1
  fi
}

DRY_RUN=false
UPDATE_MODE=false
UPDATE_CT_ID=""
PLAIN_MODE=false
SETUP_ARGS=("$@")

usage() {
  echo "Usage: bash install.sh [--branch <name>] [--dry-run] [--update [ctid]] [--plain]"
  echo "       bash setup.sh [--dry-run] [--update [ctid]] [--plain]"
  echo ""
  echo "  On Proxmox, prefer install.sh so git is not required on the host:"
  echo "    Download the tagged install.sh, verify its SHA-256, then run: bash install.sh"
  echo ""
  echo "  --dry-run       Show the selected plan and stop before making changes"
  echo "  --update [ctid] Update an existing Guest Portal LXC instead of creating a new one"
  echo "  --plain         Print the LXC build readout with no emoji and no colour"
  echo "  --help          Show this help"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --plain)
      PLAIN_MODE=true
      shift
      ;;
    --update)
      UPDATE_MODE=true
      if [[ "${2:-}" =~ ^[0-9]+$ ]]; then
        UPDATE_CT_ID="$2"
        shift 2
      else
        shift
      fi
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      msg_error "Unknown argument: $1"
      usage
      exit 1
      ;;
  esac
done

header_info() {
  clear
  if declare -F readout_banner >/dev/null 2>&1; then
    readout_banner "Guest Portal"
  else
    echo -e "${BL}"
    echo '   ____                 _     ____            _        _ '
    echo '  / ___|_   _  ___  ___| |_  |  _ \ ___  _ __| |_ __ _| |'
    echo ' | |  _| | | |/ _ \/ __| __| | |_) / _ \|  __| __/ _` | |'
    echo ' | |_| | |_| |  __/\__ \ |_  |  __/ (_) | |  | || (_| | |'
    echo '  \____|\__,_|\___||___/\__| |_|   \___/|_|   \__\__,_|_|'
    echo -e "${CL}"
  fi
  echo -e "${TAB}${DGN}Proxmox LXC Installer${CL}"
  echo ""
}

# ─── Defaults ───────────────────────────────────────────────────────────────

var_hostname="guest-portal"
var_cpu=1
var_ram=512
var_disk=4
var_bridge="vmbr0"
# Default kept beside the other container settings. The network prompt writes
# CT_NET_STRING itself (dhcp or a static CIDR) and does not read this value.
# shellcheck disable=SC2034
var_net="dhcp"
var_os_template=""
var_rootfs_storage="local-lvm"
var_repo="https://github.com/bon1wheel636/guest-portal.git"
# Pin bootstrap downloads. v1.4.0 is the release tag. Override with a full
# 40-character commit SHA. Branch names such as main are refused.
gp_bootstrap_ref() {
  local ref="${GUEST_PORTAL_BOOTSTRAP_REF:-v1.4.0}"
  if [[ "$ref" =~ ^[0-9a-fA-F]{40}$ || "$ref" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf '%s' "$ref"
    return 0
  fi
  msg_error "Refusing bootstrap ref. Use a 40-character commit SHA or a vX.Y.Z tag."
  exit 1
}
var_bootstrap_ref="$(gp_bootstrap_ref)"
var_repo_raw="https://raw.githubusercontent.com/bon1wheel636/guest-portal/${var_bootstrap_ref}"
var_app_dir="/opt/guest-portal"
var_app_user="guestportal"
var_app_group="guestportal"
var_unprivileged=1

install_updateguest_command() {
  local target_ct="$1"
  # Only the first install passes "first". That is the one time the checkout
  # origin is recorded as the install source.
  local admin_flag=""
  if [[ "${2:-}" == "first" ]]; then
    admin_flag="--record-source"
  fi
  # --install-admin refreshes updateguest and the login message, and refuses
  # to overwrite a same-named file that is not ours. Older checkouts only
  # have the plain install.
  # Never execute the checkout copy. Use the root-owned command, or a
  # download into a new directory under /var/lib/guest-portal.
  pct exec "$target_ct" -- bash -c "
    set -e
    installed=/usr/local/bin/updateguest
    if [ -f \"\$installed\" ] && [ ! -L \"\$installed\" ]; then
      owner=\$(stat -c %u \"\$installed\")
      mode=\$(stat -c %a \"\$installed\")
      if [ \"\$owner\" = 0 ] && [ \$((8#\$mode & 022)) -eq 0 ]; then
        \"\$installed\" --install-admin ${admin_flag}
        exit 0
      fi
    fi
    if [ -L /var/lib/guest-portal ]; then
      echo 'Refusing bootstrap: /var/lib/guest-portal is a symlink' >&2
      exit 1
    fi
    install -d -o root -g root -m 0700 /var/lib/guest-portal
    stage=\$(mktemp -d /var/lib/guest-portal/bootstrap.XXXXXX)
    dest=\"\$stage/updateguest.sh\"
    manifest=\"\$stage/MANIFEST.md\"
    if [ -e \"\$dest\" ]; then
      echo 'Refusing bootstrap: download path already exists' >&2
      exit 1
    fi
    if ! curl -fsSL '${var_repo_raw}/scripts/updateguest.sh' -o \"\$dest\"; then
      echo 'Download failed: ${var_repo_raw}/scripts/updateguest.sh' >&2
      exit 1
    fi
    if ! curl -fsSL '${var_repo_raw}/MANIFEST.md' -o \"\$manifest\"; then
      echo 'Download failed: ${var_repo_raw}/MANIFEST.md' >&2
      exit 1
    fi
    expect=\$(awk -F'\`' '\$2 == \"scripts/updateguest.sh\" { print \$4; exit }' \"\$manifest\")
    got=\$(sha256sum \"\$dest\" | awk 'NR==1 { print \$1 }')
    if [ -z \"\$expect\" ] || [ \"\$got\" != \"\$expect\" ]; then
      echo 'Refusing scripts/updateguest.sh: SHA-256 does not match MANIFEST.md at ${var_bootstrap_ref}' >&2
      exit 1
    fi
    install -o root -g root -m 755 \"\$dest\" /usr/local/bin/updateguest
    /usr/local/bin/updateguest --install-admin ${admin_flag}
  "
}

resolve_script_dir() {
  local source="${BASH_SOURCE[0]:-}"
  local real=""
  # A pipe, stdin, or process substitution is not a checkout. /dev/fd
  # paths can look like files, so reject them before readlink.
  [[ -n "$source" ]] || return 1
  case "$source" in
    /dev/fd/*|/proc/*/fd/*|/dev/stdin|-) return 1 ;;
  esac
  [[ -f "$source" ]] || return 1
  # Absolute readlink, so an inherited PATH or an exported function
  # cannot point this at another helper.
  real="$(/usr/bin/readlink -f "$source" 2>/dev/null || true)"
  [[ -n "$real" && -f "$real" ]] || return 1
  case "$real" in
    /dev/fd/*|/proc/*/fd/*|/dev/stdin) return 1 ;;
  esac
  /usr/bin/dirname "$real"
}

# Owner is root or the owner of this script. Group or other write is refused.
gp_mode_owner_ok() {
  local path="$1"
  local script_uid="$2"
  local uid="" mode=""
  uid="$(/usr/bin/stat -c %u "$path")"
  mode="$(/usr/bin/stat -c %a "$path")"
  if [[ "$uid" != "0" && "$uid" != "$script_uid" ]]; then
    return 1
  fi
  if (( (8#$mode & 8#022) != 0 )); then
    return 1
  fi
  return 0
}

# Walk scripts/lib/readout.sh under the resolved script directory.
# Every component must be a real directory or file, not a symlink, and
# must stay owned by root or the script owner without group/other write.
gp_helper_path_ok() {
  local script_dir="$1"
  local script_uid="$2"
  local part="" current="$script_dir"
  local resolved=""
  gp_mode_owner_ok "$script_dir" "$script_uid" || return 1
  for part in scripts lib readout.sh; do
    current="${current}/${part}"
    [[ -e "$current" && ! -L "$current" ]] || return 1
    gp_mode_owner_ok "$current" "$script_uid" || return 1
  done
  [[ -f "$current" ]] || return 1
  resolved="$(/usr/bin/readlink -f "$current" 2>/dev/null || true)"
  [[ -n "$resolved" && "$resolved" == "$current" ]] || return 1
  case "$resolved" in
    "$script_dir"/*) ;;
    *) return 1 ;;
  esac
  printf '%s' "$resolved"
}

gp_manifest_sha256() {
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
}

gp_verify_against_manifest() {
  local file="$1"
  local relpath="$2"
  local manifest="$3"
  local expect="" got="" out=""
  expect="$(gp_manifest_sha256 "$manifest" "$relpath")"
  out="$(/usr/bin/sha256sum -- "$file")"
  got="${out%% *}"
  if [[ -z "$expect" || "$got" != "$expect" ]]; then
    msg_error "Refusing ${relpath}: SHA-256 does not match MANIFEST.md."
    exit 1
  fi
}

# Load the shared LXC build readout helper from the real directory that
# holds this script. A git checkout and install.sh both place the helper
# there. Never source a helper from the caller's working directory, and
# never download one: setup.sh runs as root, the v1.4.0 pin does not
# contain this file, and unverified remote code must not be sourced.
# A piped or process-substituted setup.sh must use install.sh instead.
# A git checkout is hashed against MANIFEST.md next to setup.sh.
gp_load_readout() {
  local gp_readout_lib=""
  local script_dir="" script_real="" script_uid="" manifest=""
  # Ignore an inherited gp_readout_lib. Only the helper next to this
  # script may be sourced. No other inherited variable chooses the path.
  if script_dir="$(resolve_script_dir)"; then
    script_real="$(/usr/bin/readlink -f "${BASH_SOURCE[0]}")"
    script_uid="$(/usr/bin/stat -c %u "$script_real")"
    manifest="${script_dir}/MANIFEST.md"
    if [[ -f "$manifest" && ! -L "$manifest" ]] && gp_mode_owner_ok "$manifest" "$script_uid"; then
      gp_verify_against_manifest "$script_real" "setup.sh" "$manifest"
      if gp_readout_lib="$(gp_helper_path_ok "$script_dir" "$script_uid")"; then
        gp_verify_against_manifest "$gp_readout_lib" "scripts/lib/readout.sh" "$manifest"
      else
        gp_readout_lib=""
      fi
    fi
  fi
  if [[ -z "$gp_readout_lib" ]]; then
    msg_error "Missing scripts/lib/readout.sh next to setup.sh. Use install.sh or a git checkout."
    exit 1
  fi
  # Hash again immediately before source.
  gp_verify_against_manifest "$gp_readout_lib" "scripts/lib/readout.sh" "$manifest"
  # shellcheck source=scripts/lib/readout.sh
  # shellcheck disable=SC1091
  builtin source "$gp_readout_lib"
}

gp_xtrace_save=""
gp_xtrace_off() {
  gp_xtrace_save="$-"
  set +x
}
gp_xtrace_restore() {
  case "$gp_xtrace_save" in
    *x*) set -x ;;
  esac
  gp_xtrace_save=""
}

gp_enable_readout_messages() {
  msg_info() { readout_step_start "$1"; }
  msg_ok() { readout_step_ok "$1"; }
  msg_error() {
    if [[ "${READOUT_STEP_OPEN:-0}" == "1" ]]; then
      readout_step_fail "$1" >&2
    else
      readout_fail "$1" >&2
    fi
  }
}

gp_readout_on_err() {
  local rc="${1:-1}"
  trap - ERR INT
  if [[ "${READOUT_STEP_OPEN:-0}" == "1" ]]; then
    readout_step_fail || true
  fi
  exit "$rc"
}

gp_readout_on_int() {
  trap - ERR INT
  if [[ "${READOUT_STEP_OPEN:-0}" == "1" ]]; then
    readout_step_fail || true
  fi
  exit 130
}

gp_commit_pair() {
  local dir="${1:-}"
  local short full
  if [[ -n "$dir" ]]; then
    read -r short full < <(readout_git_sha "$dir")
  else
    short="unavailable"
    full="unavailable"
  fi
  printf '%s %s\n' "$short" "$full"
}

gp_print_commit_lines() {
  local dir="" short full
  if dir="$(resolve_script_dir)"; then
    :
  else
    dir=""
  fi
  read -r short full < <(gp_commit_pair "$dir")
  if [[ "$full" == "unavailable" ]]; then
    printf 'Engine commit: unavailable\n'
    printf 'Scripts commit: unavailable\n'
    printf 'Script commit: unavailable\n'
  else
    printf 'Engine commit: %s (%s)\n' "$short" "$full"
    printf 'Scripts commit: %s (%s)\n' "$short" "$full"
    readout_script_sha "$dir"
  fi
  printf 'Bootstrap ref: %s\n' "$var_bootstrap_ref"
}

gp_print_build_readout() {
  local mode="$1"
  local os_label="${2:-debian 13 preferred, debian 12 fallback}"
  local storage_label="${3:-auto (local-lvm or local-zfs)}"
  local ipv4_label="${CT_IP_DISPLAY}"
  if [[ "${ipv4_label}" == "DHCP" ]]; then
    ipv4_label="dhcp"
  fi

  readout_mode "$mode" "$(readout_node_name)"
  readout_host_line
  gp_print_commit_lines

  # readout_settings_block reads these names. They stay unexported.
  # shellcheck disable=SC2034
  READOUT_OS="$os_label"
  # shellcheck disable=SC2034
  READOUT_CT_TYPE="$(printf '%s' "$CT_PRIVILEGE_DISPLAY" | tr '[:upper:]' '[:lower:]')"
  # shellcheck disable=SC2034
  READOUT_CT_ID="$CT_ID"
  # shellcheck disable=SC2034
  READOUT_HOSTNAME="$CT_HOSTNAME"
  # shellcheck disable=SC2034
  READOUT_DISK="${CT_DISK} GB on ${storage_label}"
  # shellcheck disable=SC2034
  READOUT_CORES="$CT_CPU"
  # shellcheck disable=SC2034
  READOUT_RAM="${CT_RAM} MiB"
  # shellcheck disable=SC2034
  READOUT_BRIDGE="$CT_BRIDGE"
  # shellcheck disable=SC2034
  READOUT_IPV4="$ipv4_label"
  # shellcheck disable=SC2034
  READOUT_IPV6="off"
  # shellcheck disable=SC2034
  READOUT_FUSE="disabled"
  # shellcheck disable=SC2034
  READOUT_NESTING="enabled"
  # shellcheck disable=SC2034
  READOUT_KEYCTL="disabled"
  # shellcheck disable=SC2034
  READOUT_GPU="none"
  # shellcheck disable=SC2034
  READOUT_PROTECTION="disabled"
  # shellcheck disable=SC2034
  READOUT_TIMEZONE="host"
  # shellcheck disable=SC2034
  READOUT_VERBOSE="off"
  readout_settings_block
  if [[ -n "${CT_GATEWAY:-}" ]]; then
    readout_setting "$READOUT_ICON_IPV4" "Gateway" "$CT_GATEWAY"
  fi
  if [[ -n "${CT_DNS:-}" ]]; then
    readout_setting "" "DNS" "$CT_DNS"
  fi
  readout_setting "" "Storage" "$storage_label"
  # The admin password is asked later. Do not claim it is unset yet.
  readout_setting "" "Admin password" "pending"
}

gp_local_settings_line() {
  local path="/var/lib/guest-portal/settings.local"
  if [[ -L "$path" ]]; then
    readout_fail "Local settings/defaults: ${path} is a symlink"
  elif [[ -f "$path" ]]; then
    readout_validated "Local settings/defaults: present"
  elif [[ -e "$path" ]]; then
    readout_fail "Local settings/defaults: ${path} is not a regular file"
  else
    readout_validated "Local settings/defaults: not saved on this host"
  fi
}

gp_print_validation_lines() {
  local storage_line=""
  if storage_line="$(readout_storage_line "$var_rootfs_storage")"; then
    readout_validated "Storage ${storage_line}"
  else
    readout_fail "Storage ${storage_line}"
  fi
  readout_validated "Template present and valid: ${var_os_template}"
  gp_local_settings_line
}

gp_load_readout
if [[ "$PLAIN_MODE" == "true" ]]; then
  readout_init --plain
else
  readout_init "${SETUP_ARGS[@]}"
fi
gp_enable_readout_messages
trap 'gp_readout_on_err $?' ERR
trap gp_readout_on_int INT

# ─── Pre-flight Checks ─────────────────────────────────────────────────────

header_info

if [[ "$(id -u)" -ne 0 ]]; then
  msg_error "This script must be run as root on a Proxmox host."
  exit 1
fi

if ! command -v pct &>/dev/null; then
  msg_error "pct command not found. Run this script on a Proxmox host."
  exit 1
fi

fetch_nginx_template() {
  local dest="$1"
  local script_dir=""
  if script_dir="$(resolve_script_dir)" && [[ -f "${script_dir}/nginx/guestportal.conf" ]]; then
    cp "${script_dir}/nginx/guestportal.conf" "$dest"
    return 0
  fi
  curl -fsSL "${var_repo_raw}/nginx/guestportal.conf" -o "$dest"
}

detect_os_template() {
  local template=""

  pick_newest_template() {
    local pattern="$1"
    pveam list local 2>/dev/null | awk -v pat="$pattern" '$1 ~ pat {print $1}' | sort -V | tail -1
  }

  if command -v pveam >/dev/null 2>&1; then
    # Prefer Debian 13 (current stable). Fall back to Debian 12 (oldstable/LTS).
    template=$(pick_newest_template 'debian-13-standard')
    if [[ -z "$template" ]]; then
      template=$(pick_newest_template 'debian-12-standard')
    fi
  fi

  if [[ -n "$template" ]]; then
    var_os_template="$template"
    return 0
  fi

  msg_error "No Debian 13 or Debian 12 LXC template found on this Proxmox node."
  echo "" >&2
  echo -e "${INFO}${YW}New installs prefer debian-13-standard, then debian-12-standard.${CL}" >&2
  echo -e "${INFO}${YW}Download a template, then rerun the installer:${CL}" >&2
  echo -e "${TAB}  pveam update" >&2
  echo -e "${TAB}  pveam available | grep -E 'debian-13|debian-12'" >&2
  echo -e "${TAB}  pveam download local debian-13-standard" >&2
  echo -e "${TAB}  pveam download local debian-12-standard   # fallback" >&2
  echo -e "${TAB}  pveam list local" >&2
  exit 1
}

detect_rootfs_storage() {
  local candidate=""
  for candidate in local-lvm local-zfs; do
    if pvesm status 2>/dev/null | awk 'NR>1 {print $1}' | grep -Fxq "$candidate"; then
      var_rootfs_storage="$candidate"
      return 0
    fi
  done

  msg_error "Could not find container rootfs storage (expected local-lvm or local-zfs)."
  echo "" >&2
  echo -e "${INFO}${YW}Check available storage:${CL}" >&2
  echo -e "${TAB}  pvesm status" >&2
  exit 1
}

validate_bridge() {
  local bridge="$1"
  if ip link show "$bridge" &>/dev/null; then
    return 0
  fi

  msg_error "Network bridge '${bridge}' was not found on this host."
  echo "" >&2
  echo -e "${INFO}${YW}Available bridges:${CL}" >&2
  ip -br link show type bridge 2>/dev/null | awk '{print "    " $1}' >&2 || true
  exit 1
}

ensure_ct_id_available() {
  local ct_id="$1"
  if pct status "$ct_id" &>/dev/null; then
    msg_error "Container ID ${ct_id} is already in use."
    echo -e "${TAB}  pct list" >&2
    exit 1
  fi
}

print_pct_create_help() {
  echo "" >&2
  echo -e "${INFO}${YW}Common fixes:${CL}" >&2
  echo -e "${TAB}  pveam update && pveam download local debian-13-standard" >&2
  echo -e "${TAB}  pveam download local debian-12-standard   # fallback" >&2
  echo -e "${TAB}  pveam list local" >&2
  echo -e "${TAB}  pvesm status" >&2
  echo -e "${TAB}  ip -br link show type bridge" >&2
  echo -e "${TAB}  pct list" >&2
}

run_pct_create() {
  local ct_id="$1"
  shift
  local output=""

  if output=$(pct create "$ct_id" "$@" 2>&1); then
    return 0
  fi

  msg_error "Failed to create LXC container ${ct_id}"
  echo "$output" >&2
  print_pct_create_help
  exit 1
}

run_pct_start() {
  local ct_id="$1"
  local output=""

  if output=$(pct start "$ct_id" 2>&1); then
    return 0
  fi

  msg_error "Failed to start LXC container ${ct_id}"
  echo "$output" >&2
  exit 1
}

# Auto-detect next available CT ID
NEXT_ID=$(pvesh get /cluster/nextid 2>/dev/null || echo "100")

prompt_yes_no() {
  local prompt="$1"
  local default="${2:-n}"
  local answer
  answer=""
  gp_read_reply answer 0 "${prompt} [y/n] (default: ${default}): " || true
  answer=${answer:-$default}
  [[ "${answer,,}" == "y" ]]
}

detect_existing_installs() {
  pct list 2>/dev/null | awk -v name="$var_hostname" 'NR > 1 && $4 == name { print $1 }'
}

select_existing_ct() {
  local existing_ids="$1"
  if [[ -n "$UPDATE_CT_ID" ]]; then
    echo "$UPDATE_CT_ID"
    return
  fi

  if [[ -n "$existing_ids" ]]; then
    echo "$existing_ids" | awk 'NR == 1 { print; exit }'
    return
  fi

  UPDATE_CT_ID=""
  gp_read_reply UPDATE_CT_ID 0 "  Existing container ID to update: " || true
  echo "$UPDATE_CT_ID"
}

update_existing_install() {
  local target_ct="$1"

  if ! pct status "$target_ct" >/dev/null 2>&1; then
    msg_error "Container ${target_ct} was not found."
    exit 1
  fi

  header_info
  echo -e "${TAB}${BOLD}Update Existing Guest Portal Install${CL}"
  echo ""
  readout_mode "Update" "$(readout_node_name)"
  readout_host_line
  gp_print_commit_lines
  readout_setting "$READOUT_ICON_ID" "CT ID" "$target_ct"
  echo -e "${INFO}${YW}The updater prompts before code, service, app state, NAS path, or restart changes.${CL}"
  echo ""

  if [[ "$DRY_RUN" == "true" ]]; then
    echo -e "${TAB}${BOLD}Dry run only. Planned checks:${CL}"
    printf '%s' "${TAB}  - Detect app path ("
    printf '%s' "${var_app_dir}"
    printf '%s\n' " or legacy /root/guest-portal)"
    echo -e "${TAB}  - Update git checkout and npm dependencies if approved"
    printf '%s' "${TAB}  - Ensure "
    printf '%s' "${var_app_user}"
    printf '%s\n' " service user and ownership if approved"
    echo -e "${TAB}  - Rewrite hardened systemd service if approved"
    echo -e "${TAB}  - Optionally validate and set a NAS upload path"
    echo -e "${TAB}  - Restart guest-portal only if approved"
    exit 0
  fi

  if prompt_yes_no "  Update application code and npm dependencies?" "y"; then
    msg_info "Updating application code"
    pct exec "$target_ct" -- bash -c "
      set -e
      groupadd --system '${var_app_group}' 2>/dev/null || true
      id -u '${var_app_user}' >/dev/null 2>&1 || useradd --system --gid '${var_app_group}' --home-dir '${var_app_dir}' --shell /usr/sbin/nologin '${var_app_user}'
      mkdir -p '${var_app_dir}' /etc/guest-portal
      if [ -d '${var_app_dir}/.git' ]; then
        true
      elif [ -d '/root/guest-portal/.git' ]; then
        cp -a /root/guest-portal/. '${var_app_dir}/'
      else
        git clone '${var_repo}' '${var_app_dir}'
      fi
      chown -R '${var_app_user}:${var_app_group}' '${var_app_dir}' /etc/guest-portal
      su -s /bin/bash -c \"cd '${var_app_dir}' && git checkout -- . && git pull --ff-only && npm install && { git checkout -- package-lock.json || true; }\" '${var_app_user}'
      mkdir -p '${var_app_dir}/uploads/backgrounds'
      chown -R '${var_app_user}:${var_app_group}' '${var_app_dir}' /etc/guest-portal
    " >/dev/null 2>&1
    install_updateguest_command "$target_ct"
    msg_ok "Application code updated"
  fi

  if prompt_yes_no "  Install or refresh the in-container updateguest command?" "y"; then
    msg_info "Installing updateguest command"
    install_updateguest_command "$target_ct"
    msg_ok "updateguest command installed"
  fi

  if prompt_yes_no "  Initialize missing state files and fix /etc/guest-portal ownership?" "y"; then
    msg_info "Updating app state ownership"
    pct exec "$target_ct" -- bash -c "
      mkdir -p /etc/guest-portal
      [ -f /etc/guest-portal/sessions.json ] || echo '{}' > /etc/guest-portal/sessions.json
      [ -f /etc/guest-portal/guest-tokens.json ] || echo '{}' > /etc/guest-portal/guest-tokens.json
      chown -R '${var_app_user}:${var_app_group}' /etc/guest-portal
    " >/dev/null 2>&1
    msg_ok "App state ownership updated"
  fi

  if prompt_yes_no "  Rewrite hardened systemd service?" "y"; then
    msg_info "Writing systemd service"
    pct exec "$target_ct" -- bash -c "
cat > /etc/systemd/system/guest-portal.service << 'UNIT'
[Unit]
Description=Guest Portal Node.js Server
After=network.target

[Service]
Type=simple
User=${var_app_user}
Group=${var_app_group}
WorkingDirectory=${var_app_dir}
ExecStart=/usr/bin/env node server.js
Restart=always
RestartSec=5
Environment=NODE_ENV=production
UMask=0077
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadWritePaths=/etc/guest-portal ${var_app_dir}/uploads /mnt

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload >/dev/null 2>&1
systemctl enable guest-portal >/dev/null 2>&1
    " >/dev/null 2>&1
    msg_ok "Systemd service updated"
  fi

  if prompt_yes_no "  Change upload path to an existing mounted directory?" "n"; then
    update_mount=""
    gp_read_reply update_mount 0 "  Existing mounted upload path (default: /mnt/nas/guest-photos): " || true
    update_mount=${update_mount:-/mnt/nas/guest-photos}

    # The mount path is a positional argument so it is never interpolated into the remote shell.
    # shellcheck disable=SC2016
    if ! require_safe_nas_value "Upload path" "$update_mount"; then
      msg_error "Upload path was not changed."
    elif pct exec "$target_ct" -- bash -c '
      mount_path="$1"
      app_user="$2"
      [ -d "$mount_path" ] && su -s /bin/sh -c '\''test -w "$1"'\'' "$app_user" unused "$mount_path"
    ' _ "$update_mount" "$var_app_user" 2>/dev/null; then
      UPDATE_MOUNT_B64=$(printf '%s' "$update_mount" | base64 -w0)
      msg_info "Updating upload path"
      pct exec "$target_ct" -- bash -c '
        mount_path="$1"
        app_user="$2"
        app_group="$3"
        mount_b64="$4"
        su -s /bin/sh -c '\''mkdir -p "$1/backgrounds"'\'' "$app_user" unused "$mount_path"
        export MOUNT_B64="$mount_b64"
        node -e "var fs=require(\"fs\");var c=JSON.parse(fs.readFileSync(\"/etc/guest-portal/config.json\",\"utf8\"));c.uploadDir=Buffer.from(process.env.MOUNT_B64,\"base64\").toString();fs.writeFileSync(\"/etc/guest-portal/config.json\",JSON.stringify(c,null,2))"
        chown -R "${app_user}:${app_group}" /etc/guest-portal
      ' _ "$update_mount" "$var_app_user" "$var_app_group" "$UPDATE_MOUNT_B64" >/dev/null 2>&1
      msg_ok "Upload path updated"
    else
      msg_error "Path does not exist or is not writable by ${var_app_user}. Upload path was not changed."
    fi
  fi

  if prompt_yes_no "  Restart guest-portal service now?" "y"; then
    msg_info "Restarting guest-portal"
    pct exec "$target_ct" -- systemctl restart guest-portal >/dev/null 2>&1
    msg_ok "guest-portal restarted"
  fi

  echo ""
  echo -e "${CM}${GN}Existing Guest Portal update complete.${CL}"
  exit 0
}

EXISTING_CT_IDS=$(detect_existing_installs)
if [[ "$UPDATE_MODE" == "true" || -n "$EXISTING_CT_IDS" ]]; then
  if [[ "$UPDATE_MODE" == "true" ]]; then
    UPDATE_TARGET_CT=$(select_existing_ct "$EXISTING_CT_IDS")
    update_existing_install "$UPDATE_TARGET_CT"
  elif prompt_yes_no "Existing ${var_hostname} container(s) found (${EXISTING_CT_IDS//$'\n'/, }). Update one instead of creating a new container?" "y"; then
    UPDATE_TARGET_CT=$(select_existing_ct "$EXISTING_CT_IDS")
    update_existing_install "$UPDATE_TARGET_CT"
  fi
fi

# ─── Settings Selection ────────────────────────────────────────────────────

echo -e "${TAB}${BOLD}How would you like to configure the container?${CL}"
echo ""
echo -e "${TAB}  1)  Use Default Settings"
echo -e "${TAB}  2)  Advanced Settings (customize everything)"
echo ""
SETTINGS_CHOICE=""
gp_read_reply SETTINGS_CHOICE 0 "  Select [1/2] (default: 1): " || true
SETTINGS_CHOICE=${SETTINGS_CHOICE:-1}

CT_ID="$NEXT_ID"
CT_HOSTNAME="$var_hostname"
CT_CPU="$var_cpu"
CT_RAM="$var_ram"
CT_DISK="$var_disk"
CT_BRIDGE="$var_bridge"
CT_NET_STRING=""
CT_IP_DISPLAY="DHCP"
CT_UNPRIVILEGED="$var_unprivileged"
CT_PRIVILEGE_DISPLAY="Unprivileged"

if [[ "$SETTINGS_CHOICE" == "2" ]]; then
  header_info
  echo -e "${TAB}${BOLD}Advanced Container Settings${CL}"
  echo ""

  # CT ID
  input=""
  gp_read_reply input 0 "  Container ID (default: ${NEXT_ID}): " || true
  CT_ID=${input:-$NEXT_ID}

  # Validate CT ID is not in use
  while pct status "$CT_ID" &>/dev/null; do
    printf '%b' "${TAB}${RD}CT ID "
    printf '%s' "${CT_ID}"
    printf '%b\n' " is already in use.${CL}"
    CT_ID=""
    gp_read_reply CT_ID 0 "  Container ID: " || true
  done

  # Hostname
  input=""
  gp_read_reply input 0 "  Hostname (default: ${var_hostname}): " || true
  CT_HOSTNAME=${input:-$var_hostname}

  # Disk Size
  input=""
  gp_read_reply input 0 "  Disk Size in GB (default: ${var_disk}): " || true
  CT_DISK=${input:-$var_disk}

  # CPU Cores
  input=""
  gp_read_reply input 0 "  CPU Cores (default: ${var_cpu}): " || true
  CT_CPU=${input:-$var_cpu}

  # RAM
  input=""
  gp_read_reply input 0 "  RAM in MiB (default: ${var_ram}): " || true
  CT_RAM=${input:-$var_ram}

  # Network Bridge
  echo ""
  echo -e "${TAB}Available bridges:"
  brctl show 2>/dev/null | awk 'NR>1 && $1 != "" {print "    " $1}' || echo "    vmbr0"
  echo ""
  input=""
  gp_read_reply input 0 "  Network Bridge (default: ${var_bridge}): " || true
  CT_BRIDGE=${input:-$var_bridge}

  # Network: DHCP vs Static
  echo ""
  echo -e "${TAB}IPv4 Configuration:"
  echo -e "${TAB}  1)  DHCP"
  echo -e "${TAB}  2)  Static IP"
  echo ""
  net_choice=""
  gp_read_reply net_choice 0 "  Select [1/2] (default: 1): " || true
  net_choice=${net_choice:-1}

  if [[ "$net_choice" == "2" ]]; then
    CT_STATIC_IP=""
    gp_read_reply CT_STATIC_IP 0 "  Static IP (CIDR, e.g. 192.168.1.100/24): " || true
    CT_GATEWAY=""
    gp_read_reply CT_GATEWAY 0 "  Gateway (e.g. 192.168.1.1): " || true
    CT_DNS=""
    gp_read_reply CT_DNS 0 "  DNS Server (default: 1.1.1.1): " || true
    CT_DNS=${CT_DNS:-"1.1.1.1"}
    CT_NET_STRING="name=eth0,bridge=${CT_BRIDGE},ip=${CT_STATIC_IP},gw=${CT_GATEWAY}"
    CT_IP_DISPLAY="${CT_STATIC_IP}"
  else
    CT_NET_STRING="name=eth0,bridge=${CT_BRIDGE},ip=dhcp"
    CT_IP_DISPLAY="DHCP"
  fi

  # Container privilege mode
  echo ""
  echo -e "${TAB}Container Isolation:"
  echo -e "${TAB}  1)  Unprivileged (recommended)"
  echo -e "${TAB}  2)  Privileged (only if container-managed NFS/SMB mounting requires it)"
  echo ""
  privilege_choice=""
  gp_read_reply privilege_choice 0 "  Select [1/2] (default: 1): " || true
  privilege_choice=${privilege_choice:-1}
  if [[ "$privilege_choice" == "2" ]]; then
    CT_UNPRIVILEGED=0
    CT_PRIVILEGE_DISPLAY="Privileged"
  fi
else
  CT_NET_STRING="name=eth0,bridge=${CT_BRIDGE},ip=dhcp"
fi

# ─── Display Summary ───────────────────────────────────────────────────────

header_info
echo -e "${TAB}${BOLD}Container Configuration Summary${CL}"
echo ""
if [[ "$SETTINGS_CHOICE" == "2" ]]; then
  gp_print_build_readout "Advanced"
else
  gp_print_build_readout "Default"
fi
echo ""
confirm=""
gp_read_reply confirm 0 "  Continue with these settings? [y/n] (default: y): " || true
confirm=${confirm:-y}
if [[ "${confirm,,}" != "y" ]]; then
  echo "Setup cancelled."
  exit 0
fi

if [[ "$DRY_RUN" == "true" ]]; then
  echo ""
  echo -e "${TAB}${BOLD}Dry run complete. No containers, files, services, or mounts were changed.${CL}"
  printf '%s' "${TAB}  Planned app path: "
  printf '%s\n' "${var_app_dir}"
  printf '%s' "${TAB}  Planned service user: "
  printf '%s\n' "${var_app_user}"
  echo -e "${TAB}  Planned isolation: ${CT_PRIVILEGE_DISPLAY}"
  exit 0
fi

detect_os_template
detect_rootfs_storage
validate_bridge "$CT_BRIDGE"
ensure_ct_id_available "$CT_ID"

# ─── Create Container ──────────────────────────────────────────────────────

header_info
gp_os_label="$var_os_template"
case "$var_os_template" in
  *debian-13*) gp_os_label="debian 13" ;;
  *debian-12*) gp_os_label="debian 12" ;;
esac
if [[ "$SETTINGS_CHOICE" == "2" ]]; then
  gp_print_build_readout "Advanced" "$gp_os_label" "$var_rootfs_storage"
else
  gp_print_build_readout "Default" "$gp_os_label" "$var_rootfs_storage"
fi
readout_creating "a Guest Portal LXC"
gp_print_validation_lines
echo ""
msg_info "Creating LXC container ${CT_ID}"
run_pct_create "$CT_ID" "$var_os_template" \
  --hostname "$CT_HOSTNAME" \
  --cores "$CT_CPU" \
  --memory "$CT_RAM" \
  --net0 "$CT_NET_STRING" \
  --rootfs "${var_rootfs_storage}:${CT_DISK}" \
  --onboot 1 \
  --features nesting=1 \
  --unprivileged "$CT_UNPRIVILEGED"
msg_ok "Created LXC container ${CT_ID}"

msg_info "Starting container"
run_pct_start "$CT_ID"
# Wait for container to be fully running
sleep 3
msg_ok "Started container"

# ─── Install Dependencies Inside Container ──────────────────────────────────

msg_info "Updating OS and installing dependencies"
pct exec "$CT_ID" -- bash -c "
  apt-get update >/dev/null 2>&1 &&
  apt-get install -y git curl nodejs npm >/dev/null 2>&1
" >/dev/null 2>&1
msg_ok "Installed OS dependencies"

# ─── Service User ───────────────────────────────────────────────────────────

msg_info "Creating application service user"
pct exec "$CT_ID" -- bash -c "
  groupadd --system '${var_app_group}' 2>/dev/null || true
  id -u '${var_app_user}' >/dev/null 2>&1 || useradd --system --gid '${var_app_group}' --home-dir '${var_app_dir}' --shell /usr/sbin/nologin '${var_app_user}'
  mkdir -p '${var_app_dir}' /etc/guest-portal
  chown '${var_app_user}:${var_app_group}' '${var_app_dir}' /etc/guest-portal
" >/dev/null 2>&1
msg_ok "Application service user ready"

# ─── Clone Repository Inside Container ──────────────────────────────────────

msg_info "Cloning Guest Portal repository"
pct exec "$CT_ID" -- bash -c "
  git clone ${var_repo} '${var_app_dir}' >/dev/null 2>&1
" >/dev/null 2>&1
msg_ok "Cloned repository into container"

msg_info "Installing Node.js dependencies"
pct exec "$CT_ID" -- bash -c "
  cd '${var_app_dir}' && npm install >/dev/null 2>&1 && { git checkout -- package-lock.json || true; }
  mkdir -p '${var_app_dir}/uploads/backgrounds'
  chown -R '${var_app_user}:${var_app_group}' '${var_app_dir}' /etc/guest-portal
" >/dev/null 2>&1
install_updateguest_command "$CT_ID" first
msg_ok "Installed Node.js dependencies"

# ─── Guest Room Configuration ───────────────────────────────────────────────

header_info
echo -e "${TAB}${BOLD}Guest Room Configuration${CL}"
echo ""
echo -e "${INFO}${YW}Configure rooms with Home Assistant dashboard URLs.${CL}"
echo -e "${TAB}  You can also add/remove rooms later from the Admin panel."
echo ""

ROOM_COUNT=""
gp_read_reply ROOM_COUNT 0 "  Number of guest rooms to configure now (default: 2): " || true
ROOM_COUNT=${ROOM_COUNT:-2}

declare -a ROOMS
for (( i=1; i<=ROOM_COUNT; i++ )); do
  echo ""
  ROOM_NAME=""
  gp_read_reply ROOM_NAME 0 "  Room ${i} name: " || true
  ROOM_URL=""
  gp_read_reply ROOM_URL 0 "  Room ${i} dashboard URL: " || true
  ROOM_JSON=$(ROOM_NAME="$ROOM_NAME" ROOM_URL="$ROOM_URL" node -e "console.log(JSON.stringify({name:process.env.ROOM_NAME,dashboardUrl:process.env.ROOM_URL}))")
  ROOMS+=("$ROOM_JSON")
done

# ─── Admin Credentials ──────────────────────────────────────────────────────

header_info
echo -e "${TAB}${BOLD}Admin Account Setup${CL}"
echo ""
echo -e "${INFO}${YW}Set the admin username and password for the admin panel.${CL}"
echo -e "${TAB}  You can also skip this and set up via the web UI on first visit."
echo ""
echo -e "${TAB}  1)  Set credentials now"
echo -e "${TAB}  2)  Skip — configure via web UI later"
echo ""
admin_choice=""
gp_read_reply admin_choice 0 "  Select [1/2] (default: 1): " || true
admin_choice=${admin_choice:-1}

ADMIN_USER=""
ADMIN_HASH=""
ADMIN_PASS=""

if [[ "$admin_choice" == "1" ]]; then
  ADMIN_USER=""
  gp_read_reply ADMIN_USER 0 "  Admin username (default: admin): " || true
  ADMIN_USER=${ADMIN_USER:-admin}
  ADMIN_USER="${ADMIN_USER// /}"

  if ! [[ "$ADMIN_USER" =~ ^[a-zA-Z0-9_-]{3,50}$ ]]; then
    msg_error "Username must be 3-50 characters: letters, numbers, underscore, hyphen only."
    exit 1
  fi

  while true; do
    gp_xtrace_off
    ADMIN_PASS=""
    gp_read_reply ADMIN_PASS 1 "  Admin password: " || true
    echo
    if [[ ${#ADMIN_PASS} -lt 12 ]]; then
      echo -e "${TAB}${RD}Password must be at least 12 characters. Try again.${CL}"
      continue
    fi
    ADMIN_PASS_CONFIRM=""
    gp_read_reply ADMIN_PASS_CONFIRM 1 "  Confirm password: " || true
    echo
    if [[ "$ADMIN_PASS" == "$ADMIN_PASS_CONFIRM" ]]; then
      unset ADMIN_PASS_CONFIRM
      break
    fi
    unset ADMIN_PASS ADMIN_PASS_CONFIRM
    gp_xtrace_restore
    echo -e "${TAB}${RD}Passwords do not match. Try again.${CL}"
  done

  msg_info "Hashing admin password"
  # Pass the password on stdin. Do not put it on the pct exec argument list.
  # The remote script is single-quoted so the container expands its own variables.
  # New hashes use cost 12.
  # shellcheck disable=SC2016
  ADMIN_HASH=$(printf '%s' "$ADMIN_PASS" | pct exec "$CT_ID" -- bash -c '
    umask 077
    tmp="$(mktemp /root/gp-admin.XXXXXX)"
    trap '\''rm -f "$tmp"'\'' EXIT
    cat > "$tmp"
    node -e "require(\"bcrypt\").hash(require(\"fs\").readFileSync(process.argv[1],\"utf8\"),12).then(console.log)" "$tmp"
    rc=$?
    rm -f "$tmp"
    trap - EXIT
    exit "$rc"
  ')
  msg_ok "Admin credentials configured (${ADMIN_USER})"
  readout_setting "" "Admin password" "$(readout_mask_secret "${ADMIN_PASS:-}")"
  unset ADMIN_PASS
  gp_xtrace_restore
else
  readout_setting "" "Admin password" "$(readout_mask_secret "")"
fi

# ─── Write Config Files ────────────────────────────────────────────────────

msg_info "Writing configuration files"
pct exec "$CT_ID" -- bash -c "umask 077; mkdir -p /etc/guest-portal; chmod 700 /etc/guest-portal"

# Build rooms JSON
ROOMS_JSON=$(ROOM_DATA="$(printf '%s\n' "${ROOMS[@]}")" node -e "
  var rooms = process.env.ROOM_DATA.trim().split('\n').filter(Boolean);
  console.log(JSON.stringify(rooms.map(function(r) { return JSON.parse(r); })));
")
ROOMS_JSON_B64=$(printf '%s' "$ROOMS_JSON" | base64 -w0)

if [[ -n "$ADMIN_HASH" ]]; then
  ADMIN_USER_B64=$(printf '%s' "$ADMIN_USER" | base64 -w0)
  ADMIN_HASH_B64=$(printf '%s' "$ADMIN_HASH" | base64 -w0)

  pct exec "$CT_ID" -- bash -c "
    export USER_B64=$ADMIN_USER_B64 HASH_B64=$ADMIN_HASH_B64
    node -e 'var fs=require(\"fs\");var path=\"/etc/guest-portal/config.json\";var created=!fs.existsSync(path);var c=created?{}:JSON.parse(fs.readFileSync(path,\"utf8\"));c.adminUser=Buffer.from(process.env.USER_B64,\"base64\").toString();c.adminHash=Buffer.from(process.env.HASH_B64,\"base64\").toString();if(c.uploadDir===undefined)c.uploadDir=\"\";if(!c.sessionExpirationMinutes)c.sessionExpirationMinutes=10;if(!c.adminSessionTimeoutMinutes)c.adminSessionTimeoutMinutes=720;if(created){c.listenHost=\"127.0.0.1\";c.trustedProxy=\"loopback\";c.unifiTlsInsecure=false;c.requireVerifiedUnifiClient=true;}fs.writeFileSync(path,JSON.stringify(c,null,2),{mode:0o600})'
    rm -f /etc/guest-portal/setup-token
  "
else
  pct exec "$CT_ID" -- bash -c "
    if [ ! -f /etc/guest-portal/config.json ]; then
      node -e 'var fs=require(\"fs\");var c={adminUser:\"admin\",adminHash:\"<bcrypt_hash_placeholder>\",uploadDir:\"\",sessionExpirationMinutes:10,adminSessionTimeoutMinutes:720,listenHost:\"127.0.0.1\",trustedProxy:\"loopback\",unifiTlsInsecure:false,requireVerifiedUnifiClient:true};fs.writeFileSync(\"/etc/guest-portal/config.json\",JSON.stringify(c,null,2),{mode:0o600})'
    else
      echo 'Existing config.json found — skipping overwrite'
    fi
  "
fi

pct exec "$CT_ID" -- bash -c "
  if [ ! -f /etc/guest-portal/storage.json ]; then
    export ROOMS_B64=$ROOMS_JSON_B64
    node -e 'var fs=require(\"fs\");var s={rooms:JSON.parse(Buffer.from(process.env.ROOMS_B64,\"base64\").toString()),guests:[]};fs.writeFileSync(\"/etc/guest-portal/storage.json\",JSON.stringify(s,null,2))'
  else
    echo 'Existing storage.json found — skipping overwrite'
  fi
"
pct exec "$CT_ID" -- bash -c "
  umask 077
  [ -f /etc/guest-portal/sessions.json ] || echo '{}' > /etc/guest-portal/sessions.json
  [ -f /etc/guest-portal/guest-tokens.json ] || echo '{}' > /etc/guest-portal/guest-tokens.json
  chmod 700 /etc/guest-portal
  chmod 600 /etc/guest-portal/*.json 2>/dev/null || true
  if grep -q '<bcrypt_hash_placeholder>' /etc/guest-portal/config.json 2>/dev/null; then
    [ -f /etc/guest-portal/setup-token ] || openssl rand -hex 24 > /etc/guest-portal/setup-token
    chmod 600 /etc/guest-portal/setup-token
  fi
  chown -R '${var_app_user}:${var_app_group}' /etc/guest-portal '${var_app_dir}/uploads'
"
msg_ok "Configuration files written"
if pct exec "$CT_ID" -- test -f /etc/guest-portal/setup-token; then
  echo -e "${INFO}${YW}Admin setup token is in the container at /etc/guest-portal/setup-token (mode 0600).${CL}"
fi

APP_UID=$(pct exec "$CT_ID" -- id -u "${var_app_user}" | tr -d '[:space:]')
APP_GID=$(pct exec "$CT_ID" -- id -g "${var_app_user}" | tr -d '[:space:]')

# ─── Systemd Service ───────────────────────────────────────────────────────

msg_info "Setting up systemd service"
pct exec "$CT_ID" -- bash -c "
cat > /etc/systemd/system/guest-portal.service << 'UNIT'
[Unit]
Description=Guest Portal Node.js Server
After=network.target

[Service]
Type=simple
User=${var_app_user}
Group=${var_app_group}
WorkingDirectory=${var_app_dir}
ExecStart=/usr/bin/env node server.js
Restart=always
RestartSec=5
Environment=NODE_ENV=production
UMask=0077
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadWritePaths=/etc/guest-portal ${var_app_dir}/uploads /mnt

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload >/dev/null 2>&1
systemctl enable guest-portal >/dev/null 2>&1
systemctl start guest-portal >/dev/null 2>&1
"
msg_ok "Systemd service enabled and started"

# ─── NAS Storage Setup ─────────────────────────────────────────────────────

header_info
echo -e "${TAB}${BOLD}Photo Upload Storage${CL}"
echo ""
printf '%b' "${INFO}${YW}By default, photos are stored locally at "
printf '%s' "${var_app_dir}"
printf '%b\n' "/uploads/${CL}"
echo -e "${TAB}  For unprivileged LXCs, prefer mounting NAS storage on the Proxmox host"
echo -e "${TAB}  and bind-mounting it into the container, then choose option 3."
echo ""
echo -e "${TAB}  1)  Mount an NFS share"
echo -e "${TAB}  2)  Mount an SMB/CIFS share"
echo -e "${TAB}  3)  Use an existing mounted directory"
echo -e "${TAB}  4)  Skip — use local storage (configure later in Admin panel)"
echo ""
storage_choice=""
gp_read_reply storage_choice 0 "  Select [1/2/3/4] (default: 4): " || true
storage_choice=${storage_choice:-4}

if [[ "$CT_UNPRIVILEGED" == "1" && ( "$storage_choice" == "1" || "$storage_choice" == "2" ) ]]; then
  echo ""
  echo -e "${INFO}${YW}Container-managed NFS/SMB mounts often require privileged containers or extra Proxmox features.${CL}"
  echo -e "${TAB}  Recommended: mount the NAS share on the Proxmox host, bind-mount it into this LXC,"
  echo -e "${TAB}  then rerun setup or configure option 3 with that in-container path."
  mount_confirm=""
  gp_read_reply mount_confirm 0 "  Continue with container-managed mounting anyway? [y/n] (default: n): " || true
  mount_confirm=${mount_confirm:-n}
  if [[ "${mount_confirm,,}" != "y" ]]; then
    storage_choice=4
  fi
fi

case "$storage_choice" in
  1)
    echo ""
    nas_ip=""
    gp_read_reply nas_ip 0 "  NFS server (e.g. 192.0.2.50): " || true
    nas_export=""
    gp_read_reply nas_export 0 "  NFS export path (e.g. /volume1/guest-photos): " || true
    nas_mount=""
    gp_read_reply nas_mount 0 "  Mount point (default: /mnt/nas/guest-photos): " || true
    nas_mount=${nas_mount:-/mnt/nas/guest-photos}

    if ! require_safe_nas_value "NFS server" "$nas_ip" \
      || ! require_safe_nas_value "NFS export path" "$nas_export" \
      || ! require_safe_nas_value "Mount point" "$nas_mount"; then
      echo -e "${INFO}${YW}NAS values were not written. Configure the upload path later in the Admin panel.${CL}"
    else
    msg_info "Installing NFS client and mounting share"
    NAS_IP_B64=$(printf '%s' "$nas_ip" | base64 -w0)
    NAS_EXPORT_B64=$(printf '%s' "$nas_export" | base64 -w0)
    NAS_MOUNT_B64=$(printf '%s' "$nas_mount" | base64 -w0)
    pct exec "$CT_ID" -- bash -c "
      export NAS_IP_B64=$NAS_IP_B64 NAS_EXPORT_B64=$NAS_EXPORT_B64 NAS_MOUNT_B64=$NAS_MOUNT_B64
      nas_ip=\$(printf '%s' \"\$NAS_IP_B64\" | base64 -d)
      nas_export=\$(printf '%s' \"\$NAS_EXPORT_B64\" | base64 -d)
      nas_mount=\$(printf '%s' \"\$NAS_MOUNT_B64\" | base64 -d)
      apt-get install -y nfs-common >/dev/null 2>&1 &&
      mkdir -p \"\$nas_mount\" &&
      mount -t nfs -o nosuid,nodev,noexec \"\${nas_ip}:\${nas_export}\" \"\$nas_mount\" &&
      mkdir -p \"\$nas_mount/backgrounds\" &&
      (chown -R '${var_app_user}:${var_app_group}' \"\$nas_mount\" 2>/dev/null || true) &&
      echo \"\${nas_ip}:\${nas_export} \${nas_mount} nfs defaults,_netdev,nosuid,nodev,noexec 0 0\" >> /etc/fstab
    "

    # shellcheck disable=SC2016
    if pct exec "$CT_ID" -- bash -c '
      mount_path="$1"
      app_user="$2"
      mountpoint -q "$mount_path" && su -s /bin/sh -c '\''test -w "$1"'\'' "$app_user" unused "$mount_path"
    ' _ "$nas_mount" "$var_app_user" 2>/dev/null; then
      msg_ok "NFS share mounted at ${nas_mount}"

      NAS_MOUNT_B64=$(printf '%s' "$nas_mount" | base64 -w0)
      pct exec "$CT_ID" -- bash -c "
        export MOUNT_B64=$NAS_MOUNT_B64
        node -e 'var fs=require(\"fs\");var c=JSON.parse(fs.readFileSync(\"/etc/guest-portal/config.json\",\"utf8\"));c.uploadDir=Buffer.from(process.env.MOUNT_B64,\"base64\").toString();fs.writeFileSync(\"/etc/guest-portal/config.json\",JSON.stringify(c,null,2))'
        chown -R '${var_app_user}:${var_app_group}' /etc/guest-portal
      "
      pct exec "$CT_ID" -- systemctl restart guest-portal
      msg_ok "Upload path set to ${nas_mount}"
    else
      msg_error "Mount failed or is not writable by ${var_app_user}. Check NAS export permissions."
      echo -e "${INFO}${YW}You can configure the upload path later in the Admin panel.${CL}"
    fi
    fi
    ;;
  2)
    echo ""
    nas_ip=""
    gp_read_reply nas_ip 0 "  SMB server (e.g. 192.0.2.50): " || true
    smb_share=""
    gp_read_reply smb_share 0 "  SMB share name (e.g. guest-photos): " || true
    smb_user=""
    gp_read_reply smb_user 0 "  SMB username: " || true
    gp_xtrace_off
    smb_pass=""
    gp_read_reply smb_pass 1 "  SMB password: " || true
    echo
    readout_setting "" "SMB password" "$(readout_mask_secret "${smb_pass:-}")"
    nas_mount=""
    gp_read_reply nas_mount 0 "  Mount point (default: /mnt/nas/guest-photos): " || true
    nas_mount=${nas_mount:-/mnt/nas/guest-photos}

    if ! require_safe_nas_value "SMB server" "$nas_ip" \
      || ! require_safe_nas_value "SMB share name" "$smb_share" \
      || ! require_safe_nas_value "SMB username" "$smb_user" \
      || ! require_safe_nas_value "Mount point" "$nas_mount"; then
      echo -e "${INFO}${YW}NAS values were not written. Configure the upload path later in the Admin panel.${CL}"
    elif ! smb_password_is_safe "$smb_pass"; then
      msg_error "SMB password contains a newline or other control character."
      echo -e "${INFO}${YW}NAS values were not written. Configure the upload path later in the Admin panel.${CL}"
    else
    msg_info "Installing CIFS client and mounting share"
    # Username and password travel on stdin. NAS host, share, and mount path
    # travel as base64 so they are not interpolated into the remote shell.
    NAS_IP_B64=$(printf '%s' "$nas_ip" | base64 -w0)
    SMB_SHARE_B64=$(printf '%s' "$smb_share" | base64 -w0)
    NAS_MOUNT_B64=$(printf '%s' "$nas_mount" | base64 -w0)
    printf '%s\n%s\n' "$smb_user" "$smb_pass" | pct exec "$CT_ID" -- bash -c "
      IFS= read -r smb_u || exit 1
      IFS= read -r smb_p || exit 1
      umask 077
      tmp=\"\$(mktemp /root/gp-smb.XXXXXX)\"
      trap 'rm -f \"\$tmp\"' EXIT
      printf 'username=%s\npassword=%s\n' \"\$smb_u\" \"\$smb_p\" > \"\$tmp\"
      unset smb_u smb_p
      nas_ip=\$(printf '%s' '$NAS_IP_B64' | base64 -d)
      smb_share=\$(printf '%s' '$SMB_SHARE_B64' | base64 -d)
      nas_mount=\$(printf '%s' '$NAS_MOUNT_B64' | base64 -d)
      rc=0
      apt-get install -y cifs-utils >/dev/null 2>&1 </dev/null || rc=\$?
      if [[ \"\$rc\" -eq 0 ]]; then
        mkdir -p \"\$nas_mount\" || rc=\$?
      fi
      if [[ \"\$rc\" -eq 0 ]]; then
        install -o root -g root -m 0600 \"\$tmp\" /etc/guest-portal/.smbcredentials || rc=\$?
      fi
      if [[ \"\$rc\" -eq 0 ]]; then
        mount -t cifs \"//\${nas_ip}/\${smb_share}\" \"\$nas_mount\" -o credentials=/etc/guest-portal/.smbcredentials,uid=${APP_UID},gid=${APP_GID},file_mode=0660,dir_mode=0770,nosuid,nodev,noexec || rc=\$?
      fi
      if [[ \"\$rc\" -eq 0 ]]; then
        mkdir -p \"\$nas_mount/backgrounds\" || rc=\$?
      fi
      if [[ \"\$rc\" -eq 0 ]]; then
        echo \"//\${nas_ip}/\${smb_share} \${nas_mount} cifs credentials=/etc/guest-portal/.smbcredentials,uid=${APP_UID},gid=${APP_GID},file_mode=0660,dir_mode=0770,nosuid,nodev,noexec,_netdev 0 0\" >> /etc/fstab || rc=\$?
      fi
      rm -f \"\$tmp\"
      trap - EXIT
      exit \"\$rc\"
    "
    unset smb_pass
    gp_xtrace_restore

    # shellcheck disable=SC2016
    if pct exec "$CT_ID" -- bash -c '
      mount_path="$1"
      app_user="$2"
      mountpoint -q "$mount_path" && su -s /bin/sh -c '\''test -w "$1"'\'' "$app_user" unused "$mount_path"
    ' _ "$nas_mount" "$var_app_user" 2>/dev/null; then
      msg_ok "SMB share mounted at ${nas_mount}"

      NAS_MOUNT_B64=$(printf '%s' "$nas_mount" | base64 -w0)
      pct exec "$CT_ID" -- bash -c "
        export MOUNT_B64=$NAS_MOUNT_B64
        node -e 'var fs=require(\"fs\");var c=JSON.parse(fs.readFileSync(\"/etc/guest-portal/config.json\",\"utf8\"));c.uploadDir=Buffer.from(process.env.MOUNT_B64,\"base64\").toString();fs.writeFileSync(\"/etc/guest-portal/config.json\",JSON.stringify(c,null,2))'
        chown -R '${var_app_user}:${var_app_group}' /etc/guest-portal
      "
      pct exec "$CT_ID" -- systemctl restart guest-portal
      msg_ok "Upload path set to ${nas_mount}"
    else
      msg_error "Mount failed or is not writable by ${var_app_user}. Check NAS/SMB permissions."
      echo -e "${INFO}${YW}You can configure the upload path later in the Admin panel.${CL}"
    fi
    fi
    ;;
  3)
    echo ""
    nas_mount=""
    gp_read_reply nas_mount 0 "  Existing mounted upload path (default: /mnt/nas/guest-photos): " || true
    nas_mount=${nas_mount:-/mnt/nas/guest-photos}

    # shellcheck disable=SC2016
    if ! require_safe_nas_value "Upload path" "$nas_mount"; then
      echo -e "${INFO}${YW}Create or bind-mount the NAS path first, then configure it in the Admin panel.${CL}"
    elif pct exec "$CT_ID" -- bash -c '
      mount_path="$1"
      app_user="$2"
      [ -d "$mount_path" ] && su -s /bin/sh -c '\''test -w "$1"'\'' "$app_user" unused "$mount_path"
    ' _ "$nas_mount" "$var_app_user" 2>/dev/null; then
      NAS_MOUNT_B64=$(printf '%s' "$nas_mount" | base64 -w0)
      # shellcheck disable=SC2016
      pct exec "$CT_ID" -- bash -c '
        mount_path="$1"
        app_user="$2"
        app_group="$3"
        mount_b64="$4"
        su -s /bin/sh -c '\''mkdir -p "$1/backgrounds"'\'' "$app_user" unused "$mount_path"
        export MOUNT_B64="$mount_b64"
        node -e "var fs=require(\"fs\");var c=JSON.parse(fs.readFileSync(\"/etc/guest-portal/config.json\",\"utf8\"));c.uploadDir=Buffer.from(process.env.MOUNT_B64,\"base64\").toString();fs.writeFileSync(\"/etc/guest-portal/config.json\",JSON.stringify(c,null,2))"
        chown -R "${app_user}:${app_group}" /etc/guest-portal
      ' _ "$nas_mount" "$var_app_user" "$var_app_group" "$NAS_MOUNT_B64"
      pct exec "$CT_ID" -- systemctl restart guest-portal
      msg_ok "Upload path set to existing mount ${nas_mount}"
    else
      msg_error "Path does not exist or is not writable by ${var_app_user}."
      echo -e "${INFO}${YW}Create or bind-mount the NAS path first, then configure it in the Admin panel.${CL}"
    fi
    ;;
  4)
    echo -e "${CM}${GN}Using default local storage${CL}"
    echo -e "${INFO}${YW}Configure NAS mount later from Admin panel > Upload Storage Path.${CL}"
    ;;
  *)
    echo -e "${CM}${GN}Using default local storage${CL}"
    ;;
esac

# ─── Reverse Proxy Setup ───────────────────────────────────────────────────

# A reverse proxy on another host cannot reach a loopback-only listener.
# Bind Node to the LXC address and trust only that proxy hop. A refused or
# skipped proxy leaves both listenHost and trustedProxy unchanged.
gp_warn_setup_proxy_skip() {
  echo -e "${INFO}${YW}trustedProxy stays loopback-only, and Node stays on 127.0.0.1.${CL}" >&2
  echo -e "${INFO}${YW}Behind a reverse proxy on another host, admin access from the LAN may be locked out because every client looks like the proxy, rate limits apply to the proxy as one client, and Secure cookies or HTTPS detection may break.${CL}" >&2
  echo -e "${INFO}${YW}Set listenHost and trustedProxy later in /etc/guest-portal/config.json, then restart guest-portal.${CL}" >&2
}

gp_validate_setup_proxy() {
  local raw="$1"
  local helper="${GP_TRUSTED_PROXY_HELPER:-}"
  if [[ -n "$helper" ]]; then
    PROXY_RAW="$raw" TRUSTED_PROXY_HELPER="$helper" node -e '
      const { normalizeTrustedProxy } = require(process.env.TRUSTED_PROXY_HELPER);
      const result = normalizeTrustedProxy(process.env.PROXY_RAW || "");
      if (!result.ok) {
        process.stderr.write(result.error + "\n");
        process.exit(1);
      }
      process.stdout.write(result.value);
    '
    return
  fi
  local proxy_b64
  proxy_b64=$(printf '%s' "$raw" | base64 -w0)
  pct exec "$CT_ID" -- bash -c "
    proxy=\$(printf '%s' '$proxy_b64' | base64 -d)
    PROXY_RAW=\"\$proxy\" node -e '
      const { normalizeTrustedProxy } = require(\"/opt/guest-portal/security-helpers.js\");
      const result = normalizeTrustedProxy(process.env.PROXY_RAW || \"\");
      if (!result.ok) {
        process.stderr.write(result.error + \"\\n\");
        process.exit(1);
      }
      process.stdout.write(result.value);
    '
  "
}

# Prints the normalized proxy. Returns 0 when valid, 2 when the user skips,
# and 1 when a non-interactive value is refused. Writes nothing to config.
gp_prompt_trusted_proxy() {
  local answer="${1:-}"
  local normalized=""
  if [[ ! -t 0 || ! -t 1 ]]; then
    if [[ -z "${answer// }" ]]; then
      gp_warn_setup_proxy_skip
      return 2
    fi
    if normalized=$(gp_validate_setup_proxy "$answer"); then
      printf '%s' "$normalized"
      return 0
    fi
    echo -e "${INFO}${YW}That proxy address was refused. listenHost and trustedProxy were left unchanged.${CL}" >&2
    gp_warn_setup_proxy_skip
    return 1
  fi
  local tries=0
  while true; do
    if [[ -z "${answer// }" ]]; then
      if ! read -r -p "  Reverse proxy IP or CIDR (example 192.0.2.8, blank or skip to leave loopback): " answer; then
        echo -e "${INFO}${YW}No proxy address was entered. listenHost and trustedProxy were left unchanged.${CL}" >&2
        gp_warn_setup_proxy_skip
        return 2
      fi
    fi
    if [[ -z "${answer// }" || "${answer,,}" == "skip" ]]; then
      gp_warn_setup_proxy_skip
      return 2
    fi
    if normalized=$(gp_validate_setup_proxy "$answer"); then
      printf '%s' "$normalized"
      return 0
    fi
    tries=$((tries + 1))
    if [[ "$tries" -ge 5 ]]; then
      echo -e "${INFO}${YW}That proxy address was refused too many times. listenHost and trustedProxy were left unchanged.${CL}" >&2
      gp_warn_setup_proxy_skip
      return 2
    fi
    echo -e "${INFO}${YW}That proxy address was refused. Use an IPv4 or IPv6 address or CIDR, not a catch-all.${CL}" >&2
    answer=""
  done
}

gp_set_remote_proxy_listen() {
  local listen_ip="$1"
  local proxy_ip="$2"
  local listen_b64 proxy_b64 normalized=""
  if normalized=$(gp_prompt_trusted_proxy "$proxy_ip"); then
    proxy_ip="$normalized"
  else
    # Skip or a refused non-interactive value leaves the install unchanged.
    return 0
  fi
  listen_b64=$(printf '%s' "$listen_ip" | base64 -w0)
  proxy_b64=$(printf '%s' "$proxy_ip" | base64 -w0)
  pct exec "$CT_ID" -- bash -c "
    export LISTEN_B64='$listen_b64' PROXY_B64='$proxy_b64'
    node -e 'var fs=require(\"fs\");var p=\"/etc/guest-portal/config.json\";var c=JSON.parse(fs.readFileSync(p,\"utf8\"));c.listenHost=Buffer.from(process.env.LISTEN_B64,\"base64\").toString();var proxy=Buffer.from(process.env.PROXY_B64,\"base64\").toString();if(proxy)c.trustedProxy=proxy;fs.writeFileSync(p,JSON.stringify(c,null,2),{mode:0o600})'
    chmod 600 /etc/guest-portal/config.json
    systemctl restart guest-portal
  "
  echo -e "${INFO}${YW}Node now listens on ${listen_ip}:3000 so the proxy can reach it. Restrict TCP 3000 to the proxy.${CL}"
}

# Detect container IP
NODEJS_IP=$(pct exec "$CT_ID" -- hostname -I 2>/dev/null | awk '{print $1}')
if [[ -z "$NODEJS_IP" ]]; then
  echo ""
  echo -e "${INFO}${YW}Could not auto-detect container IP.${CL}"
  NODEJS_IP=""
  gp_read_reply NODEJS_IP 0 "  Enter the container IP address: " || true
fi

header_info
echo -e "${TAB}${BOLD}Reverse Proxy / HTTPS${CL}"
echo ""
printf '%b' "${GATEWAY}${DGN}Guest Portal backend: ${BGN}http://"
printf '%s' "$(readout_sanitize "${NODEJS_IP}")"
printf '%b\n' ":3000${CL}"
echo ""
echo -e "${TAB}  1)  Nginx Proxy Manager (existing instance)"
echo -e "${TAB}      ${DGN}Prints step-by-step NPM dashboard config${CL}"
echo ""
echo -e "${TAB}  2)  New NGINX container"
echo -e "${TAB}      ${DGN}Creates a dedicated LXC with auto-configured reverse proxy${CL}"
echo ""
echo -e "${TAB}  3)  Skip / Manual"
echo -e "${TAB}      ${DGN}Configure your own reverse proxy later${CL}"
echo ""
proxy_choice=""
gp_read_reply proxy_choice 0 "  Select [1/2/3] (default: 1): " || true
proxy_choice=${proxy_choice:-1}

case "$proxy_choice" in
  1)
    header_info
    echo -e "${TAB}${BOLD}Nginx Proxy Manager Configuration${CL}"
    echo ""
    echo -e "${TAB}  Add a new ${BOLD}Proxy Host${CL} in your NPM dashboard:"
    echo ""
    echo -e "${TAB}  ${BOLD}Details tab:${CL}"
    echo -e "${TAB}    Domain Names:       guestportal.yourdomain.com"
    echo -e "${TAB}    Scheme:             http"
    printf '%b' "${TAB}    Forward Hostname:   ${GN}"
    printf '%s' "$(readout_sanitize "${NODEJS_IP}")"
    printf '%b\n' "${CL}"
    echo -e "${TAB}    Forward Port:       ${GN}3000${CL}"
    echo -e "${TAB}    [x] Block Common Exploits"
    echo -e "${TAB}    [x] Websockets Support"
    echo ""
    echo -e "${TAB}  ${BOLD}SSL tab:${CL}"
    echo -e "${TAB}    [x] Request a new SSL Certificate"
    echo -e "${TAB}    [x] Use DNS Challenge for internal-only hostnames"
    echo -e "${TAB}    [x] Force SSL"
    echo -e "${TAB}    [x] HTTP/2 Support"
    echo -e "${TAB}    [x] HSTS Enabled"
    echo -e "${TAB}    Store DNS provider API tokens in NPM only, never in this repo."
    echo ""
    echo -e "${TAB}  ${BOLD}Advanced tab (optional security headers):${CL}"
    echo -e "${TAB}    add_header X-Content-Type-Options nosniff always;"
    echo -e "${TAB}    add_header X-Frame-Options DENY always;"
    echo -e "${TAB}    add_header Referrer-Policy strict-origin-when-cross-origin always;"
    echo -e "${TAB}    add_header Permissions-Policy \"camera=(), microphone=(), geolocation=()\" always;"
    echo -e "${TAB}    client_max_body_size 50M;"
    echo ""
    echo -e "${TAB}  See PROXY.md for split DNS, Cloudflare DNS challenge, and hardening notes."
    echo ""
    gp_set_remote_proxy_listen "$NODEJS_IP" ""
    ;;
  2)
    echo ""
    echo -e "${TAB}${BOLD}NGINX Container Settings${CL}"
    echo ""
    nginx_hostname=""
    gp_read_reply nginx_hostname 0 "  NGINX hostname (default: guest-portal-nginx): " || true
    nginx_hostname=${nginx_hostname:-"guest-portal-nginx"}

    NEXT_NGINX_ID=$((CT_ID + 1))
    nginx_id=""
    gp_read_reply nginx_id 0 "  NGINX container ID (default: ${NEXT_NGINX_ID}): " || true
    nginx_id=${nginx_id:-$NEXT_NGINX_ID}

    nginx_bridge=""
    gp_read_reply nginx_bridge 0 "  Network bridge (default: ${CT_BRIDGE}): " || true
    nginx_bridge=${nginx_bridge:-$CT_BRIDGE}

    echo ""
    echo -e "${TAB}  NGINX IPv4 Configuration:"
    echo -e "${TAB}    1)  DHCP"
    echo -e "${TAB}    2)  Static IP"
    echo ""
    nginx_net_choice=""
    gp_read_reply nginx_net_choice 0 "  Select [1/2] (default: 2): " || true
    nginx_net_choice=${nginx_net_choice:-2}

    if [[ "$nginx_net_choice" == "2" ]]; then
      nginx_ip=""
      gp_read_reply nginx_ip 0 "  Static IP (CIDR, e.g. 192.168.1.101/24): " || true
      nginx_gw=""
      gp_read_reply nginx_gw 0 "  Gateway (e.g. 192.168.1.1): " || true
      nginx_dns=""
      gp_read_reply nginx_dns 0 "  DNS Server (default: 1.1.1.1): " || true
      nginx_dns=${nginx_dns:-"1.1.1.1"}
      nginx_net="name=eth0,bridge=${nginx_bridge},ip=${nginx_ip},gw=${nginx_gw}"
    else
      nginx_net="name=eth0,bridge=${nginx_bridge},ip=dhcp"
    fi

    msg_info "Creating NGINX container"
    run_pct_create "$nginx_id" "$var_os_template" \
      --hostname "$nginx_hostname" \
      --cores 1 --memory 256 \
      --net0 "$nginx_net" \
      --rootfs "${var_rootfs_storage}:2" \
      --onboot 1 \
      --unprivileged 1
    msg_ok "Created NGINX container ${nginx_id}"

    msg_info "Starting NGINX container and installing nginx"
    run_pct_start "$nginx_id"
    sleep 3
    pct exec "$nginx_id" -- bash -c "apt-get update >/dev/null 2>&1 && apt-get install -y nginx >/dev/null 2>&1"
    msg_ok "NGINX installed"

    # Check if nginx config template exists locally or on GitHub
    NGINX_CONF_TMP=$(mktemp)
    if fetch_nginx_template "$NGINX_CONF_TMP"; then
      sed "s/NODEJS_CONTAINER_IP/${NODEJS_IP}/g" "$NGINX_CONF_TMP" > "${NGINX_CONF_TMP}.final"
      mv "${NGINX_CONF_TMP}.final" "$NGINX_CONF_TMP"
      msg_info "Deploying nginx config"
      pct push "$nginx_id" "$NGINX_CONF_TMP" /etc/nginx/conf.d/guestportal.conf
      rm -f "$NGINX_CONF_TMP"
      pct exec "$nginx_id" -- systemctl restart nginx
      msg_ok "NGINX configured and running"
      nginx_lxc_ip=$(pct exec "$nginx_id" -- hostname -I 2>/dev/null | awk '{print $1}')
      gp_set_remote_proxy_listen "$NODEJS_IP" "${nginx_lxc_ip:-}"
    else
      msg_info "No nginx config template found — generating basic config"
      pct exec "$nginx_id" -- bash -c "
cat > /etc/nginx/conf.d/guestportal.conf << 'NGINX'
server {
    listen 80;
    server_name guestportal.yourdomain.com;
    client_max_body_size 50M;
    add_header X-Content-Type-Options nosniff always;
    add_header X-Frame-Options DENY always;
    add_header Referrer-Policy strict-origin-when-cross-origin always;
    add_header Permissions-Policy \"camera=(), microphone=(), geolocation=()\" always;

    location / {
        proxy_pass http://${NODEJS_IP}:3000;
        proxy_set_header Host \\\$host;
        proxy_set_header X-Real-IP \\\$remote_addr;
        proxy_set_header X-Forwarded-For \\\$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \\\$scheme;
    }
}
NGINX
systemctl restart nginx
"
      msg_ok "Basic NGINX config deployed"
      nginx_lxc_ip=$(pct exec "$nginx_id" -- hostname -I 2>/dev/null | awk '{print $1}')
      gp_set_remote_proxy_listen "$NODEJS_IP" "${nginx_lxc_ip:-}"
    fi

    echo ""
    echo -e "${INFO}${YW}Install certbot for HTTPS:${CL}"
    printf '%s' "${TAB}  pct exec "
    printf '%s' "${nginx_id}"
    printf '%s\n' " -- bash -c 'apt install -y certbot python3-certbot-nginx'"
    printf '%s' "${TAB}  pct exec "
    printf '%s' "${nginx_id}"
    printf '%s\n' " -- certbot --nginx -d guestportal.yourdomain.com"
    echo ""
    ;;
  3)
    echo ""
    echo -e "${CM}${GN}Skipping reverse proxy setup${CL}"
    echo ""
    printf '%b' "${INFO}${YW}Point your reverse proxy to: ${GN}http://"
    printf '%s' "$(readout_sanitize "${NODEJS_IP}")"
    printf '%b\n' ":3000${CL}"
    echo -e "${INFO}${YW}Node listens on 127.0.0.1:3000 by default. If the proxy is on another host, set listenHost in /etc/guest-portal/config.json to ${NODEJS_IP} and trustedProxy to the proxy address, then restart guest-portal.${CL}"
    echo -e "${TAB}  See PROXY.md and the example nginx config in the repo at:"
    printf '%s' "${TAB}  "
    printf '%s\n' "${var_app_dir}/nginx/guestportal.conf"
    echo ""
    ;;
  *)
    echo -e "${CM}${GN}Skipping reverse proxy setup${CL}"
    ;;
esac

# ─── Setup Complete ────────────────────────────────────────────────────────

header_info
printf '%b\n' "${CREATING}${GN}${BOLD}Guest Portal setup has been completed successfully!${CL}"
echo ""
printf '%b' "${CONTAINERID}${BOLD}${DGN}Container ID: ${BGN}"
printf '%s' "${CT_ID}"
printf '%b' "${CL}  ("
printf '%s' "$(readout_sanitize "${CT_HOSTNAME}")"
printf '%s\n' ")"
printf '%b' "${GATEWAY}${BOLD}${DGN}Backend: ${BGN}http://"
printf '%s' "$(readout_sanitize "${NODEJS_IP}")"
printf '%b\n' ":3000${CL}"
printf '%b' "${PROXY}${BOLD}${DGN}Admin Panel: ${BGN}http://"
printf '%s' "$(readout_sanitize "${NODEJS_IP}")"
printf '%b\n' ":3000/admin.html${CL}"
echo ""
echo -e "${TAB}${BOLD}Key Paths (inside container):${CL}"
printf '%s' "${TAB}  Application:   "
printf '%s\n' "${var_app_dir}/"
echo -e "${TAB}  Config:        /etc/guest-portal/config.json"
echo -e "${TAB}  Data:          /etc/guest-portal/storage.json"
echo -e "${TAB}  Service:       systemctl status guest-portal"
echo ""
echo -e "${TAB}${BOLD}Useful Commands:${CL}"
printf '%b' "${TAB}  ${DGN}pct enter "
printf '%s' "${CT_ID}"
printf '%b\n' "${CL}                    Enter the container"
printf '%b' "${TAB}  ${DGN}pct exec "
printf '%s' "${CT_ID}"
printf '%b\n' "${CL} -- systemctl status guest-portal"
printf '%b' "${TAB}  ${DGN}pct exec "
printf '%s' "${CT_ID}"
printf '%b\n' "${CL} -- journalctl -u guest-portal -f"
echo -e "${TAB}  ${DGN}bash -c \"\$(curl -fsSL .../install.sh)\"${CL}  Install/update without git on host"
printf '%b' "${TAB}  ${DGN}pct exec "
printf '%s' "${CT_ID}"
printf '%b\n' "${CL} -- updateguest"
printf '%b' "${TAB}  ${DGN}pct exec "
printf '%s' "${CT_ID}"
printf '%b\n' "${CL} -- updateguest --dry-run"
echo ""
if [[ -z "$ADMIN_HASH" || "$ADMIN_HASH" == *"placeholder"* ]]; then
  echo -e "${INFO}${YW}Visit /admin.html to create your admin account on first login.${CL}"
else
  printf '%b' "${CM}${GN}Admin credentials are configured. Log in at /admin.html as ${BOLD}"
  printf '%s' "${ADMIN_USER}"
  printf '%b\n' "${CL}"
fi
echo ""
