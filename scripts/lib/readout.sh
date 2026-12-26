#!/usr/bin/env bash
# Self-contained install/build readout helpers for Proxmox LXC scripts.
#
# Copied from the reviewed LXC install readout helper and adapted to this
# repository's layout. It has no dependency on pct or a particular app name.
# Source it from an installer:
#
#   # shellcheck source=scripts/lib/readout.sh
#   source "$(dirname "${BASH_SOURCE[0]}")/scripts/lib/readout.sh"
#   readout_init "$@"
#   readout_banner "Guest Portal"
#
# When this file is executed, it prints a sample readout built from fake
# placeholder values (example.com, RFC 5737 / RFC 3849 addresses, <ctid>).
# That sample is what the tests compare against. It never reads a live
# homelab, a settings file with real addresses, or any secret.
#
# Plain mode (no emoji, no colour) is on when any of these is true:
#   --plain on the command line
#   NO_COLOR is set (any value, including empty, per the NO_COLOR spec)
#   READOUT_PLAIN_FORCE=1
#   stdout is not a terminal
# Colour is also skipped when TERM is dumb or unset.
#
# Secrets: readout_mask_secret prints "set" or "not set". Callers must pass
# secret values only through that helper. Do not echo tokens, passwords, or
# API keys from an installer that sources this file.

# Guard against a double source. Key off the function, not an environment
# variable: a caller that already exported READOUT_SH_LOADED must still get
# the helpers. Functions stay available either way.
if declare -F readout_init >/dev/null 2>&1; then
  if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
    return 0
  fi
  exit 0
fi

# ---------------------------------------------------------------------------
# Mode flags. readout_init() fills these in. Defaults stay safe for a source
# without init: colour and emoji stay off until a caller asks for a terminal
# readout, so a log capture never depends on the caller's locale.
# ---------------------------------------------------------------------------
READOUT_PLAIN=1
READOUT_EMOJI=0
READOUT_CURRENT_STEP=""
READOUT_STEP_OPEN=0

# ANSI colours. Empty in plain / NO_COLOR mode so a printf never emits an
# escape sequence into a log file.
READOUT_C_RESET=""
READOUT_C_BOLD=""
READOUT_C_DIM=""
READOUT_C_GREEN=""
READOUT_C_RED=""
READOUT_C_YELLOW=""
READOUT_C_CYAN=""
READOUT_C_BLUE=""

# Status marks. Fancy mode uses the glyphs the operator asked for. Plain
# mode uses ASCII tags that survive any log collector.
READOUT_MARK_OK="[ok]"
READOUT_MARK_FAIL="[fail]"
READOUT_MARK_WAIT="[..]"
READOUT_MARK_INFO="[info]"

# Setting icons. Empty strings in plain mode; the label still prints.
READOUT_ICON_OS=""
READOUT_ICON_TYPE=""
READOUT_ICON_ID=""
READOUT_ICON_HOST=""
READOUT_ICON_DISK=""
READOUT_ICON_CPU=""
READOUT_ICON_RAM=""
READOUT_ICON_BRIDGE=""
READOUT_ICON_IPV4=""
READOUT_ICON_IPV6=""
READOUT_ICON_FUSE=""
READOUT_ICON_NESTING=""
READOUT_ICON_KEYCTL=""
READOUT_ICON_GPU=""
READOUT_ICON_PROTECT=""
READOUT_ICON_TZ=""
READOUT_ICON_VERBOSE=""

# readout_apply_style
# Fill colour, emoji, and mark variables from READOUT_PLAIN.
readout_apply_style() {
  if [[ "${READOUT_PLAIN}" == "1" ]]; then
    READOUT_EMOJI=0
    READOUT_C_RESET=""
    READOUT_C_BOLD=""
    READOUT_C_DIM=""
    READOUT_C_GREEN=""
    READOUT_C_RED=""
    READOUT_C_YELLOW=""
    READOUT_C_CYAN=""
    READOUT_C_BLUE=""
    READOUT_MARK_OK="[ok]"
    READOUT_MARK_FAIL="[fail]"
    READOUT_MARK_WAIT="[..]"
    READOUT_MARK_INFO="[info]"
    READOUT_ICON_OS=""
    READOUT_ICON_TYPE=""
    READOUT_ICON_ID=""
    READOUT_ICON_HOST=""
    READOUT_ICON_DISK=""
    READOUT_ICON_CPU=""
    READOUT_ICON_RAM=""
    READOUT_ICON_BRIDGE=""
    READOUT_ICON_IPV4=""
    READOUT_ICON_IPV6=""
    READOUT_ICON_FUSE=""
    READOUT_ICON_NESTING=""
    READOUT_ICON_KEYCTL=""
    READOUT_ICON_GPU=""
    READOUT_ICON_PROTECT=""
    READOUT_ICON_TZ=""
    READOUT_ICON_VERBOSE=""
    return 0
  fi

  READOUT_EMOJI=1
  READOUT_MARK_OK="✔️"
  READOUT_MARK_FAIL="✖️"
  READOUT_MARK_WAIT="⏳"
  READOUT_MARK_INFO="ℹ️"
  READOUT_ICON_OS="💻"
  READOUT_ICON_TYPE="📦"
  READOUT_ICON_ID="🆔"
  READOUT_ICON_HOST="🏠"
  READOUT_ICON_DISK="💾"
  READOUT_ICON_CPU="⚡"
  READOUT_ICON_RAM="🧠"
  READOUT_ICON_BRIDGE="🌉"
  READOUT_ICON_IPV4="🌐"
  READOUT_ICON_IPV6="🌍"
  READOUT_ICON_FUSE="🔌"
  READOUT_ICON_NESTING="🪺"
  READOUT_ICON_KEYCTL="🔑"
  READOUT_ICON_GPU="🎮"
  READOUT_ICON_PROTECT="🛡️"
  READOUT_ICON_TZ="🕒"
  READOUT_ICON_VERBOSE="📝"

  if [[ -t 1 && "${TERM:-}" != "dumb" && -n "${TERM:-}" && -z "${NO_COLOR+x}" ]]; then
    READOUT_C_RESET=$'\033[0m'
    READOUT_C_BOLD=$'\033[1m'
    READOUT_C_DIM=$'\033[2m'
    READOUT_C_GREEN=$'\033[32m'
    READOUT_C_RED=$'\033[31m'
    READOUT_C_YELLOW=$'\033[33m'
    READOUT_C_CYAN=$'\033[36m'
    READOUT_C_BLUE=$'\033[34m'
  else
    READOUT_C_RESET=""
    READOUT_C_BOLD=""
    READOUT_C_DIM=""
    READOUT_C_GREEN=""
    READOUT_C_RED=""
    READOUT_C_YELLOW=""
    READOUT_C_CYAN=""
    READOUT_C_BLUE=""
  fi
}

# readout_init "$@"
# Parse --plain from the argument list, honour NO_COLOR / READOUT_PLAIN, and
# apply the matching style. Safe to call more than once.
readout_init() {
  local arg
  READOUT_PLAIN_REQUESTED=0
  for arg in "$@"; do
    if [[ "$arg" == "--plain" ]]; then
      READOUT_PLAIN_REQUESTED=1
    fi
  done

  # Explicit plain requests always win, including on a terminal.
  if [[ "${READOUT_PLAIN_REQUESTED}" == "1" ]] \
    || [[ -n "${NO_COLOR+x}" ]] \
    || [[ "${READOUT_PLAIN_FORCE:-0}" == "1" ]]; then
    READOUT_PLAIN=1
  elif [[ "${READOUT_FORCE_FANCY:-0}" == "1" ]]; then
    # Tests set this to exercise emoji and marks on a pipe.
    READOUT_PLAIN=0
  elif [[ ! -t 1 ]]; then
    READOUT_PLAIN=1
  else
    READOUT_PLAIN=0
  fi
  readout_apply_style
}

# readout_strip_plain_args "$@"
# Print the argument list with every --plain removed, one per line. An
# installer that starts taking flags can use this; setup.sh currently
# consumes --plain and otherwise keeps its existing flags.
readout_strip_plain_args() {
  local arg
  for arg in "$@"; do
    [[ "$arg" == "--plain" ]] && continue
    printf '%s\n' "$arg"
  done
}

# readout_mask_secret VALUE
# Print "set" when VALUE is non-empty, otherwise "not set". Never prints
# VALUE itself. Use this for every password, token, and API key.
readout_mask_secret() {
  local _readout_xtrace="$-"
  set +x
  if [[ -n "${1:-}" ]]; then
    printf 'set'
  else
    printf 'not set'
  fi
  case "$_readout_xtrace" in
    *x*) set -x ;;
  esac
}

# readout_sanitize VALUE
# Drop C0 controls and DEL byte by byte. Drop C1 only when it is the
# UTF-8 sequence C2 80 through C2 9F. Valid multibyte characters such as
# À (C3 80) stay intact, including under a non-UTF-8 locale.
readout_sanitize() {
  local value="${1:-}"
  local LC_ALL=C
  local c1=""
  value="${value//[$'\001'-$'\037'$'\177']/}"
  for c1 in $'\302\200' $'\302\201' $'\302\202' $'\302\203' $'\302\204' $'\302\205' $'\302\206' $'\302\207' \
            $'\302\210' $'\302\211' $'\302\212' $'\302\213' $'\302\214' $'\302\215' $'\302\216' $'\302\217' \
            $'\302\220' $'\302\221' $'\302\222' $'\302\223' $'\302\224' $'\302\225' $'\302\226' $'\302\227' \
            $'\302\230' $'\302\231' $'\302\232' $'\302\233' $'\302\234' $'\302\235' $'\302\236' $'\302\237'; do
    value="${value//"$c1"/}"
  done
  printf '%s' "$value"
}

# readout_short_sha FULL
# Print the first 7 hex characters of a commit, or the original string when
# it is shorter than 7 or not hex. Placeholders such as <commit> pass through.
readout_short_sha() {
  local full="${1:-}"
  if [[ "$full" =~ ^[0-9a-fA-F]{7,}$ ]]; then
    printf '%s' "${full:0:7}"
  else
    printf '%s' "$full"
  fi
}

# readout_git_sha DIR
# Print "short full" for the git checkout at DIR. When DIR is not a git
# work tree, print "unavailable unavailable". Does not contact a remote.
readout_git_sha() {
  local dir="${1:-.}"
  local full short
  if full="$(/usr/bin/env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR git -C "$dir" rev-parse HEAD 2>/dev/null)" && [[ -n "$full" ]]; then
    short="$(/usr/bin/env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR git -C "$dir" rev-parse --short HEAD 2>/dev/null || readout_short_sha "$full")"
    printf '%s %s\n' "$short" "$full"
  else
    printf 'unavailable unavailable\n'
  fi
}

# readout_pve_version
# Print the Proxmox VE version string, or "unavailable" when pveversion is
# missing, fails, or prints nothing. Tests stub pveversion on PATH.
readout_pve_version() {
  local line=""
  if command -v pveversion >/dev/null 2>&1; then
    # pipefail would otherwise abort on a non-zero pveversion or on
    # SIGPIPE (rc 141) when head closes the pipe after the first line.
    line="$(pveversion 2>/dev/null | head -n 1 || true)"
  fi
  line="$(readout_sanitize "$line")"
  if [[ -z "$line" ]]; then
    printf 'unavailable\n'
  else
    printf '%s\n' "$line"
  fi
}

# readout_kernel
# Print the running kernel release.
readout_kernel() {
  local line=""
  line="$(uname -r 2>/dev/null || true)"
  line="$(readout_sanitize "$line")"
  if [[ -z "$line" ]]; then
    printf 'unavailable\n'
  else
    printf '%s\n' "$line"
  fi
}

# readout_node_name
# Print the short hostname of the machine running the script.
readout_node_name() {
  local line=""
  line="$(hostname -s 2>/dev/null || hostname 2>/dev/null || true)"
  line="$(readout_sanitize "$line")"
  if [[ -z "$line" ]]; then
    printf 'unknown\n'
  else
    printf '%s\n' "$line"
  fi
}

# Figlet-style art for this app. Inherited READOUT_BANNER_ART is ignored.
READOUT_BANNER_ART="$(cat <<'EOF'
  ____                 _     ____            _        _
 / ___|_   _  ___  ___| |_  |  _ \ ___  _ __| |_ __ _| |
| |  _| | | |/ _ \/ __| __| | |_) / _ \| '__| __/ _` | |
| |_| | |_| |  __/\__ \ |_  |  __/ (_) | |  | || (_| | |
 \____|\__,_|\___||___/\__| |_|   \___/|_|   \__\__,_|_|
EOF
)"

# readout_banner APP
# Print an ASCII banner. APP is the product name shown under the art.
# Art comes from READOUT_BANNER_ART so a copied helper can carry this
# repository's figlet without depending on an external header cache.
readout_banner() {
  local app
  app="$(readout_sanitize "${1:-App}")"
  printf '\n'
  if [[ -n "${READOUT_BANNER_ART}" ]]; then
    printf '%s\n' "${READOUT_C_CYAN}${READOUT_C_BOLD}"
    printf '%s\n' "${READOUT_BANNER_ART}"
    printf '%s\n' "${READOUT_C_RESET}"
  fi
  printf '%s%s%s\n\n' "${READOUT_C_BOLD}" "$app" "${READOUT_C_RESET}"
}

# readout_mode MODE NODE
# MODE is Default, Advanced, Create, or Update (or another short label).
# NODE is the PVE hostname. Example: Using Default Install on node pve.example.com
readout_mode() {
  local mode node
  mode="$(readout_sanitize "${1:-Default}")"
  if [[ -n "${2:-}" ]]; then
    node="$(readout_sanitize "$2")"
  else
    node="$(readout_node_name)"
  fi
  printf '%sUsing %s Install on node %s%s\n' \
    "${READOUT_C_BOLD}${READOUT_C_BLUE}" "$mode" "$node" "${READOUT_C_RESET}"
}

# readout_host_line
# Print PVE version and running kernel on one line.
readout_host_line() {
  local pve kernel
  pve="$(readout_pve_version)"
  kernel="$(readout_kernel)"
  printf '%sPVE: %s  Kernel: %s%s\n' \
    "${READOUT_C_DIM}" "$pve" "$kernel" "${READOUT_C_RESET}"
}

# readout_script_sha DIR
# Print the short and full commit of the script checkout at DIR.
readout_script_sha() {
  local dir="${1:-.}"
  local short full
  read -r short full < <(readout_git_sha "$dir")
  if [[ "$full" == "unavailable" ]]; then
    printf 'Script commit: unavailable\n'
  else
    printf 'Script commit: %s (%s)\n' "$short" "$full"
  fi
}

# readout_setting ICON LABEL VALUE
# One setting line. ICON may be empty (plain mode). VALUE is printed as
# given; callers must mask secrets before they reach this function.
readout_setting() {
  local icon="${1:-}"
  local label="${2:-}"
  local value
  value="$(readout_sanitize "${3:-}")"
  label="$(readout_sanitize "$label")"
  if [[ -n "$icon" && "${READOUT_EMOJI}" == "1" ]]; then
    printf '%s %s%s:%s %s\n' "$icon" "${READOUT_C_BOLD}" "$label" "${READOUT_C_RESET}" "$value"
  else
    printf '%s%s:%s %s\n' "${READOUT_C_BOLD}" "$label" "${READOUT_C_RESET}" "$value"
  fi
}

# readout_settings_block
# Print the standard LXC setting list. Callers assign the READOUT_*
# variables below so this helper stays app-agnostic.
#
#   READOUT_OS, READOUT_CT_TYPE, READOUT_CT_ID, READOUT_HOSTNAME
#   READOUT_DISK, READOUT_CORES, READOUT_RAM, READOUT_BRIDGE
#   READOUT_IPV4, READOUT_IPV6, READOUT_FUSE, READOUT_NESTING
#   READOUT_KEYCTL, READOUT_GPU, READOUT_PROTECTION, READOUT_TIMEZONE
#   READOUT_VERBOSE
readout_settings_block() {
  readout_setting "$READOUT_ICON_OS" "OS/version" "${READOUT_OS:-}"
  readout_setting "$READOUT_ICON_TYPE" "CT type" "${READOUT_CT_TYPE:-}"
  readout_setting "$READOUT_ICON_ID" "CT ID" "${READOUT_CT_ID:-}"
  readout_setting "$READOUT_ICON_HOST" "Hostname" "${READOUT_HOSTNAME:-}"
  readout_setting "$READOUT_ICON_DISK" "Disk" "${READOUT_DISK:-}"
  readout_setting "$READOUT_ICON_CPU" "CPU cores" "${READOUT_CORES:-}"
  readout_setting "$READOUT_ICON_RAM" "RAM" "${READOUT_RAM:-}"
  readout_setting "$READOUT_ICON_BRIDGE" "Bridge" "${READOUT_BRIDGE:-}"
  readout_setting "$READOUT_ICON_IPV4" "IPv4" "${READOUT_IPV4:-}"
  readout_setting "$READOUT_ICON_IPV6" "IPv6" "${READOUT_IPV6:-}"
  readout_setting "$READOUT_ICON_FUSE" "FUSE" "${READOUT_FUSE:-}"
  readout_setting "$READOUT_ICON_NESTING" "Nesting" "${READOUT_NESTING:-}"
  readout_setting "$READOUT_ICON_KEYCTL" "Keyctl" "${READOUT_KEYCTL:-}"
  readout_setting "$READOUT_ICON_GPU" "GPU" "${READOUT_GPU:-}"
  readout_setting "$READOUT_ICON_PROTECT" "Protection" "${READOUT_PROTECTION:-}"
  readout_setting "$READOUT_ICON_TZ" "Timezone" "${READOUT_TIMEZONE:-}"
  readout_setting "$READOUT_ICON_VERBOSE" "Verbose" "${READOUT_VERBOSE:-}"
}

# readout_creating APP
# The line that sits between the setting list and the validated steps.
readout_creating() {
  local app="${1:-the container}"
  printf '\n%sCreating %s using the above settings%s\n\n' \
    "${READOUT_C_BOLD}${READOUT_C_CYAN}" "$app" "${READOUT_C_RESET}"
}

# readout_validated MESSAGE
# A completed check: storage, template, or where defaults were saved.
readout_validated() {
  local message
  message="$(readout_sanitize "$*")"
  printf '%s%s %s%s\n' "$READOUT_C_GREEN" "$READOUT_MARK_OK" "$message" "$READOUT_C_RESET"
}

# readout_fail MESSAGE
# A check or step that did not succeed. Does not exit; the caller decides.
readout_fail() {
  local message
  message="$(readout_sanitize "$*")"
  printf '%s%s %s%s\n' "$READOUT_C_RED" "$READOUT_MARK_FAIL" "$message" "$READOUT_C_RESET"
}

# readout_info MESSAGE
# A neutral status line. Used when a caller wants the info mark without
# opening a wait/success pair.
readout_info() {
  printf '%s%s %s%s\n' "$READOUT_C_YELLOW" "$READOUT_MARK_INFO" "$*" "$READOUT_C_RESET"
}

# readout_step_start MESSAGE
# Mark a step in progress. On a terminal in fancy mode the line is left
# without a newline so readout_step_ok / readout_step_fail can replace it.
# In plain mode, or when stdout is not a terminal, the wait line is kept
# so a log still shows that the step started.
readout_step_start() {
  READOUT_CURRENT_STEP="$(readout_sanitize "$*")"
  READOUT_STEP_OPEN=1
  if [[ "${READOUT_PLAIN}" != "1" && -t 1 ]]; then
    printf '%s%s %s%s' "$READOUT_C_YELLOW" "$READOUT_MARK_WAIT" "$READOUT_CURRENT_STEP" "$READOUT_C_RESET"
  else
    printf '%s%s %s%s\n' "$READOUT_C_YELLOW" "$READOUT_MARK_WAIT" "$READOUT_CURRENT_STEP" "$READOUT_C_RESET"
  fi
}

# readout_clear_wait_line
# Erase the in-progress line on a fancy terminal. No-op otherwise.
readout_clear_wait_line() {
  if [[ "${READOUT_PLAIN}" != "1" && -t 1 && "${READOUT_STEP_OPEN}" == "1" ]]; then
    printf '\r\033[K'
  fi
}

# readout_step_ok [MESSAGE]
# Turn the open wait line into a success line. MESSAGE defaults to the
# text passed to readout_step_start.
readout_step_ok() {
  local message
  message="$(readout_sanitize "${1:-$READOUT_CURRENT_STEP}")"
  readout_clear_wait_line
  printf '%s%s %s%s\n' "$READOUT_C_GREEN" "$READOUT_MARK_OK" "$message" "$READOUT_C_RESET"
  READOUT_STEP_OPEN=0
  READOUT_CURRENT_STEP=""
}

# readout_step_fail [MESSAGE]
# Turn the open wait line into a failure line.
readout_step_fail() {
  local message
  message="$(readout_sanitize "${1:-$READOUT_CURRENT_STEP}")"
  readout_clear_wait_line
  printf '%s%s %s%s\n' "$READOUT_C_RED" "$READOUT_MARK_FAIL" "$message" "$READOUT_C_RESET"
  READOUT_STEP_OPEN=0
  READOUT_CURRENT_STEP=""
}

# readout_run MESSAGE COMMAND [ARGS...]
# Start a step, run COMMAND, then mark success or failure. Returns the
# command's exit status so the caller can keep set -e behaviour.
readout_run() {
  local message="$1"
  shift
  local rc=0
  message="$(readout_sanitize "$message")"
  readout_step_start "$message"
  if "$@"; then
    readout_step_ok "$message"
    return 0
  else
    rc=$?
    readout_step_fail "$message"
    return "$rc"
  fi
}

# readout_human_bytes NUMBER
# Format a byte count from pvesm (KiB units in some versions, bytes in
# others). The caller passes kibibytes when the source is pvesm status,
# which reports KiB. Prints a short IEC string.
readout_human_kib() {
  local kib="${1:-0}"
  if [[ ! "$kib" =~ ^[0-9]+$ ]]; then
    printf '%s' "$kib"
    return 0
  fi
  if [[ "$kib" -ge 1073741824 ]]; then
    printf '%s TiB' "$((kib / 1073741824))"
  elif [[ "$kib" -ge 1048576 ]]; then
    printf '%s GiB' "$((kib / 1048576))"
  elif [[ "$kib" -ge 1024 ]]; then
    printf '%s MiB' "$((kib / 1024))"
  else
    printf '%s KiB' "$kib"
  fi
}

# readout_storage_line STORAGE
# Query pvesm for STORAGE and print "name (type): FREE free, USED used".
# Returns 1 when the storage is missing or pvesm is unavailable. Does not
# create or change storage. Tests stub pvesm.
readout_storage_line() {
  local storage="${1:-}"
  local line name type _status _total used avail
  if [[ -z "$storage" ]]; then
    printf 'storage name is empty'
    return 1
  fi
  if ! command -v pvesm >/dev/null 2>&1; then
    printf '%s: pvesm unavailable' "$storage"
    return 1
  fi
  # pvesm status columns: Name Type Status Total Used Available Percent
  # awk exits after the matching row, which can SIGPIPE pvesm. Under
  # pipefail that would abort the caller, so treat a pipeline failure as
  # a missing line and let the empty check below report it.
  line="$(pvesm status 2>/dev/null | awk -v s="$storage" 'NR > 1 && $1 == s {print; exit}' || true)"
  if [[ -z "$line" ]]; then
    printf '%s: not found' "$storage"
    return 1
  fi
  read -r name type _status _total used avail _ <<< "$line"
  printf '%s (%s): %s free, %s used' \
    "$name" "$type" "$(readout_human_kib "$avail")" "$(readout_human_kib "$used")"
  return 0
}

# readout_demo
# Sample readout with placeholder values only. Used by tests and by
# `bash scripts/lib/readout.sh`. Host, storage, and SHA values are fake.
readout_demo() {
  local node="${READOUT_DEMO_NODE:-pve.example.com}"
  local short="${READOUT_DEMO_SHA_SHORT:-aaaaaaa}"
  local full="${READOUT_DEMO_SHA_FULL:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}"

  readout_banner "Guest Portal"
  readout_mode "Default" "$node"
  printf 'PVE: pve-manager/9.0.0/placeholder  Kernel: 6.8.12-placeholder\n'
  printf 'Engine commit: %s (%s)\n' "$short" "$full"
  printf 'Scripts commit: %s (%s)\n' "$short" "$full"
  printf 'Script commit: %s (%s)\n' "$short" "$full"

  READOUT_OS="debian 13"
  READOUT_CT_TYPE="unprivileged"
  READOUT_CT_ID="<ctid>"
  READOUT_HOSTNAME="guest-portal"
  READOUT_DISK="4 GB on local-lvm"
  READOUT_CORES="1"
  READOUT_RAM="512 MiB"
  READOUT_BRIDGE="vmbr0"
  READOUT_IPV4="dhcp"
  READOUT_IPV6="off"
  READOUT_FUSE="disabled"
  READOUT_NESTING="enabled"
  READOUT_KEYCTL="disabled"
  READOUT_GPU="none"
  READOUT_PROTECTION="disabled"
  READOUT_TIMEZONE="host"
  READOUT_VERBOSE="off"
  readout_settings_block
  readout_setting "" "Admin password" "pending"
  readout_creating "a Guest Portal LXC"

  readout_validated "Storage local-lvm (lvmthin): 80 GiB free, 20 GiB used"
  readout_validated "Template present and valid: local:vztmpl/debian-13-standard_placeholder_amd64.tar.zst"
  readout_validated "Local settings/defaults: not saved on this host"
  readout_step_start "Creating LXC container <ctid>"
  readout_step_ok "Created LXC container <ctid>"
  readout_step_start "Starting LXC container <ctid>"
  readout_step_ok "Started LXC container <ctid>"
}

# When executed, print the sample. When sourced, define functions only.
# BASH_SOURCE[0] equals $0 for an executed script.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  readout_init "$@"
  readout_demo
fi
