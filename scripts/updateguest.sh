#!/bin/bash
# guest-portal-managed-command
# Guest Portal in-container maintenance utility.
# Run as root inside the Guest Portal LXC: updateguest
#
# This file is the admin command. Installers copy it to /usr/local/bin/updateguest.
# Do not also install a command named update: community-scripts already uses that name.
#
# GUEST_PORTAL_VERSION is only the fallback when package.json cannot be read.
# Keep it identical to package.json. The running app version is package.json.

set -euo pipefail

APP_DIR="/opt/guest-portal"
APP_USER="guestportal"
APP_GROUP="guestportal"
LEGACY_DIR="/root/guest-portal"
SERVICE_NAME="guest-portal"
GUEST_PORTAL_VERSION="1.5.0"
# Directory containing this script. /usr/local/bin when the command is installed,
# scripts/ when it is run from a checkout.
GP_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

CONFIG_DIR="${CONFIG_DIR:-/etc/guest-portal}"
DRY_RUN=false
NO_RESTART=false
ASSUME_YES=false
TRUSTED_PROXY_ARG=""

usage() {
  cat <<'EOF'
Usage: updateguest [command] [options]

With no command, in a terminal, show the maintenance menu.
Run it from any directory. Without root, it prints a short message and
re-runs itself through sudo.

Commands:
  update     Pull code, install dependencies, fix ownership, and restart
  admin      Reset the admin sign-in, or clear it for the first-run form
  repair     Fix ownership of the app and /etc/guest-portal, then restart
  restart    Restart the guest-portal service
  status     Show the checkout, service, and admin account
  set-source Record the git URL and branch used for root installs
  uninstall  Remove the admin command and the login message
  version    Print the Guest Portal version
  help       Show this help

Update options:
  --dry-run      Show planned steps without making changes
  --no-restart   Do not restart the service
  --trusted-proxy <ip/cidr>
                 Set trustedProxy when an upgraded config has not set it
  -y, --yes      Skip the confirmation prompt

Admin:
  updateguest admin            Choose a recovery action
  updateguest admin clear -y   Clear the account for the first-run form

Existing update flags still work:
  updateguest -y
  updateguest --dry-run

The install directory is GUEST_PORTAL_DIR in settings.local (not committed).
When that value is missing or unsafe, the command uses /opt/guest-portal.
Set GUEST_PORTAL_MOTD=0 in that file to hide the login message.

Examples:
  updateguest
  updateguest --help
  updateguest --version
  updateguest update -y
  updateguest update --dry-run
  updateguest status
  updateguest set-source <url> <branch>
  updateguest uninstall -y
EOF
}

update_usage() {
  cat <<'EOF'
Usage: updateguest update [options]

Options:
  --dry-run      Show planned steps without making changes
  --no-restart   Update code and dependencies but do not restart the service
  --trusted-proxy <ip/cidr>
                 Set trustedProxy when an upgraded config has not set it
  -y, --yes      Skip confirmation prompt
  -h, --help     Show this help
EOF
}

admin_usage() {
  cat <<'EOF'
Usage: updateguest admin [clear] [-y]

With no arguments, in a terminal, choose a recovery action.
clear -y removes the admin password so /admin.html shows the first-run form.
UniFi settings, rooms, and guest visits stay in place.
EOF
}

log() {
  printf '%s\n' "$*"
}

warn() {
  printf '%s\n' "$*" >&2
}

# --- install directory, admin command, login message -----------------------
# settings.local is the untracked file of live values. It is never sourced:
# a value with command substitution must not run. Only two keys are read.

gp_is_root() {
  [[ "${EUID}" -eq 0 ]]
}

gp_update_cache_file() {
  # A root run ignores GUEST_PORTAL_UPDATE_CACHE and uses the fixed path.
  if gp_is_root; then
    printf '%s' /var/cache/guest-portal/update-check
    return 0
  fi
  printf '%s' "${GUEST_PORTAL_UPDATE_CACHE:-/var/cache/guest-portal/update-check}"
}

gp_valid_install_dir() {
  local dir="$1"
  [[ "$dir" == /* ]] || return 1
  [[ "$dir" != *..* ]] || return 1
  [[ "$dir" =~ ^/[A-Za-z0-9._/-]+$ ]] || return 1
  return 0
}

# Print one settings value. Empty and return 1 when the key is missing or unsafe.
# Does not follow a symlink.
gp_read_setting() {
  local key="$1"
  local file="$2"
  local line val
  [[ -f "$file" && ! -L "$file" ]] || return 1
  line="$(grep -E "^[[:space:]]*${key}=" "$file" 2>/dev/null | tail -n 1 || true)"
  [[ -n "$line" ]] || return 1
  val="${line#*=}"
  val="${val#"${val%%[![:space:]]*}"}"
  val="${val%"${val##*[![:space:]]}"}"
  if [[ "$val" == \"*\" && "$val" == *\" ]]; then
    val="${val:1:${#val}-2}"
  elif [[ "$val" == \'*\' && "$val" == *\' ]]; then
    val="${val:1:${#val}-2}"
  fi
  # Match the characters literally. They must not be expanded.
  # shellcheck disable=SC2016
  case "$val" in
    *'$('*|*'`'*|*$'\n'*) return 1 ;;
  esac
  printf '%s' "$val"
}

# Echo the install directory. When not root, GUEST_PORTAL_SETTINGS may point
# at a copy of the file (used by the test suite). Root ignores that variable
# and reads only the fixed paths below. A symlink is never followed.
gp_install_dir_from_settings() {
  local dir candidate
  if ! gp_is_root && [[ -n "${GUEST_PORTAL_SETTINGS:-}" ]]; then
    if [[ -L "${GUEST_PORTAL_SETTINGS}" || ! -f "${GUEST_PORTAL_SETTINGS}" ]]; then
      return 1
    fi
    dir="$(gp_read_setting GUEST_PORTAL_DIR "${GUEST_PORTAL_SETTINGS}" || true)"
    if gp_valid_install_dir "$dir"; then
      printf '%s' "$dir"
      return 0
    fi
    return 1
  fi
  if gp_is_root; then
    local root_file
    root_file="$(gp_state_dir)/settings.local"
    [[ -f "$root_file" && ! -L "$root_file" && ! -L "$(dirname "$root_file")" ]] || return 1
    gp_file_is_root_locked "$root_file" || return 1
    dir="$(gp_read_setting GUEST_PORTAL_DIR "$root_file" || true)"
    if gp_valid_install_dir "$dir"; then
      printf '%s' "$dir"
      return 0
    fi
    return 1
  fi
  local -a candidates=()
  if [[ -f "${GP_SCRIPT_DIR}/../settings.local" && ! -L "${GP_SCRIPT_DIR}/../settings.local" ]]; then
    candidates+=("${GP_SCRIPT_DIR}/../settings.local")
  fi
  for candidate in "${candidates[@]}"; do
    [[ -f "$candidate" && ! -L "$candidate" ]] || continue
    dir="$(gp_read_setting GUEST_PORTAL_DIR "$candidate" || true)"
    if gp_valid_install_dir "$dir"; then
      printf '%s' "$dir"
      return 0
    fi
  done
  return 1
}

gp_configured_install_dir() {
  local configured default_dir
  configured="$(gp_install_dir_from_settings || true)"
  if [[ -n "$configured" ]]; then
    printf '%s' "$configured"
    return 0
  fi
  if gp_is_root; then
    default_dir="$APP_DIR"
  else
    default_dir="${GUEST_PORTAL_DEFAULT_DIR:-$APP_DIR}"
  fi
  printf '%s' "$default_dir"
}

gp_read_package_version() {
  local dir="$1"
  local ver=""
  [[ -f "${dir}/package.json" ]] || return 1
  ver="$(sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\([0-9][0-9A-Za-z.+-]*\)".*/\1/p' "${dir}/package.json" | head -n 1 || true)"
  [[ -n "$ver" ]] || return 1
  printf '%s' "$ver"
}

gp_warn_legacy_listen_host() {
  local config="/etc/guest-portal/config.json"
  [[ -f "$config" ]] || return 0
  if node -e 'const c=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")); process.exit(c && typeof c.listenHost==="string" && c.listenHost.trim() ? 0 : 1)' "$config"; then
    return 0
  fi
  log "This upgraded install has no listenHost, so Guest Portal is still listening on every interface."
  log "Set listenHost in /etc/guest-portal/config.json to the portal address (example 192.0.2.10), set trustedProxy to the reverse proxy address, then restart guest-portal."
  log "Allow TCP 3000 only from the reverse proxy. Example: ufw allow from 192.0.2.8 to any port 3000 proto tcp"
}

gp_print_version() {
  local dir ver=""
  dir="$(gp_configured_install_dir)"
  ver="$(gp_read_package_version "$dir" || true)"
  if [[ -z "$ver" ]]; then
    ver="${GUEST_PORTAL_VERSION}"
  fi
  printf 'updateguest %s\n' "$ver"
}

# True when this path is a Guest Portal file we are allowed to replace.
# The sentence match covers copies installed before the marker existed.
gp_path_is_ours() {
  local path="$1"
  [[ -f "$path" ]] || return 1
  if grep -q 'guest-portal-managed-command' "$path" 2>/dev/null; then
    return 0
  fi
  if grep -q 'Guest Portal in-container maintenance utility' "$path" 2>/dev/null; then
    return 0
  fi
  return 1
}

# Copy src onto dest. A same-named file that is not ours is left alone.
gp_install_managed_copy() {
  local src="$1"
  local dest="$2"
  local mode="${3:-755}"
  if [[ ! -f "$src" || -L "$src" ]]; then
    log "Skip ${dest}: source ${src} is missing."
    return 0
  fi
  if [[ -L "$dest" || -L "$(dirname "$dest")" ]]; then
    log "Refusing to install ${dest}: the path or its parent is a symlink."
    return 1
  fi
  if [[ -e "$dest" ]]; then
    if ! gp_path_is_ours "$dest"; then
      log "Leaving ${dest} unchanged because it is not a Guest Portal file."
      return 0
    fi
  fi
  mkdir -p "$(dirname "$dest")"
  install -m "$mode" "$src" "$dest"
}

# Root-owned and not group- or other-writable.
gp_file_is_root_locked() {
  local path="$1"
  local owner mode
  [[ -f "$path" && ! -L "$path" ]] || return 1
  owner="$(stat -c '%u' "$path" 2>/dev/null || echo 1)"
  mode="$(stat -c '%a' "$path" 2>/dev/null || echo 666)"
  [[ "$owner" == "0" ]] || return 1
  [[ $((8#$mode & 022)) -eq 0 ]]
}

# Every root git invocation uses this wrapper. It runs under env -i with only
# PATH, HOME, and LANG from the caller, so GIT_* and proxy variables are
# dropped. It does not read system or global git config, so
# url.*.insteadOf and pushInsteadOf cannot rewrite the recorded source. Repo-local core.sshCommand, core.fsmonitor, and
# ext helpers are overridden for this one command. safe.directory is the
# exact checkout path when a repo is given. Never safe.directory=*.
gp_git_clean() {
  local home="${HOME:-/tmp}"
  if gp_is_root; then
    home="/var/lib/guest-portal/empty-home"
    install -d -o root -g root -m 0700 "$home" 2>/dev/null || true
  fi
  timeout 30 env -i \
    PATH="${PATH:-/usr/sbin:/usr/bin:/sbin:/bin}" \
    HOME="$home" \
    LANG="${LANG:-C}" \
    GIT_CONFIG_NOSYSTEM=1 \
    GIT_CONFIG_GLOBAL=/dev/null \
    GIT_CONFIG_COUNT=0 \
    GIT_CEILING_DIRECTORIES=/ \
    GIT_TERMINAL_PROMPT=0 \
    git \
    -c core.fsmonitor=false \
    -c core.sshCommand=ssh \
    -c core.hooksPath=/dev/null \
    -c protocol.ext.allow=never \
    -c protocol.file.allow=never \
    -c http.lowSpeedLimit=1000 \
    -c http.lowSpeedTime=20 \
    "$@"
}

gp_git() {
  local repo="$1"
  shift
  gp_git_clean -c "safe.directory=${repo}" -C "$repo" "$@"
}

# Accept only a root-owned file that is not group- or other-writable. A
# checkout file is never trusted, whatever git says about it: the service
# user owns the checkout and its .git.
gp_source_is_trusted() {
  local src="$1"
  [[ -f "$src" && ! -L "$src" ]] || return 1
  gp_file_is_root_locked "$src"
}

# Install a trusted source as root:root. Refuses a symlink destination.
gp_install_root_copy() {
  local src="$1"
  local dest="$2"
  local mode="$3"
  local parent
  if [[ ! -f "$src" || -L "$src" ]]; then
    log "Refusing to install ${dest}: source ${src} is missing."
    return 1
  fi
  if [[ -e "$dest" && "$src" -ef "$dest" ]]; then
    log "Skipping copy of ${dest}: source and destination are the same file."
    return 0
  fi
  if ! gp_source_is_trusted "$src"; then
    log "Refusing to install ${dest}: ${src} is not a root-owned locked file."
    return 1
  fi
  parent="$(dirname "$dest")"
  if [[ -L "$dest" || -L "$parent" ]]; then
    log "Refusing to install ${dest}: the path or its parent is a symlink."
    return 1
  fi
  if [[ -e "$dest" ]] && ! gp_path_is_ours "$dest"; then
    log "Leaving ${dest} unchanged because it is not a Guest Portal file."
    return 0
  fi
  mkdir -p "$parent"
  if gp_is_root; then
    install -o root -g root -m "$mode" "$src" "$dest"
  else
    install -m "$mode" "$src" "$dest"
  fi
}

gp_remove_managed_file() {
  local path="$1"
  if [[ -e "$path" || -L "$path" ]]; then
    if gp_path_is_ours "$path"; then
      rm -f "$path"
      log "Removed ${path}"
    else
      log "Leaving ${path} unchanged because it is not a Guest Portal file."
    fi
  fi
}

gp_motd_source_dir() {
  if [[ -f "${GP_SCRIPT_DIR}/motd/guest-portal-motd" ]]; then
    printf '%s' "${GP_SCRIPT_DIR}/motd"
    return 0
  fi
  local dir
  dir="$(gp_configured_install_dir)"
  if [[ -f "${dir}/scripts/motd/guest-portal-motd" ]]; then
    printf '%s' "${dir}/scripts/motd"
    return 0
  fi
  return 1
}

# True when path or its parent directory is a symlink.
gp_path_or_parent_is_symlink() {
  local path="$1"
  local parent
  parent="$(dirname "$path")"
  [[ -L "$path" || -L "$parent" ]]
}

# Replace dest with stdin. The write stays in dest's directory (mktemp + mv -T)
# so a symlink is not followed. Mode and owner are set on the temp file before
# the rename. The destination path is never chmod'ed or chown'ed, so a symlink
# swapped in later is not followed.
gp_write_file_nofollow() {
  local dest="$1"
  local mode="$2"
  local owner="${3:-}"
  local parent tmp
  parent="$(dirname "$dest")"
  if gp_path_or_parent_is_symlink "$dest"; then
    log "Refusing to write ${dest}: the path or its parent is a symlink."
    return 1
  fi
  if [[ ! -d "$parent" ]]; then
    log "Refusing to write ${dest}: parent directory is missing."
    return 1
  fi
  if [[ -e "$dest" && ! -f "$dest" ]]; then
    log "Refusing to write ${dest}: not a regular file."
    return 1
  fi
  tmp="$(mktemp "${parent}/.guest-portal-write.XXXXXX")"
  if ! cat > "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  chmod "$mode" "$tmp" || { rm -f "$tmp"; return 1; }
  if gp_is_root; then
    if [[ -n "$owner" ]]; then
      chown -h "$owner" "$tmp" || { rm -f "$tmp"; return 1; }
    elif ! chown -h root:root "$tmp"; then
      rm -f "$tmp"
      return 1
    fi
  fi
  if gp_path_or_parent_is_symlink "$dest"; then
    rm -f "$tmp"
    log "Refusing to write ${dest}: the path or its parent is a symlink."
    return 1
  fi
  if ! mv -T -f "$tmp" "$dest"; then
    rm -f "$tmp"
    return 1
  fi
  return 0
}

# settings.local is root-owned under /var/lib/guest-portal. Never chmod or
# chown a copy that still sits in the service-owned checkout.
gp_secure_config_permissions() {
  mkdir -p "${CONFIG_DIR}"
  chmod 700 "${CONFIG_DIR}" 2>/dev/null || true
  local name
  for name in config.json storage.json sessions.json guest-tokens.json admin-sessions.json login-failures.json setup-token cookie-secret .smbcredentials; do
    if [[ -f "${CONFIG_DIR}/${name}" && ! -L "${CONFIG_DIR}/${name}" ]]; then
      chmod 600 "${CONFIG_DIR}/${name}" 2>/dev/null || true
    fi
  done
}

gp_chown_app_tree() {
  chown -R "${APP_USER}:${APP_GROUP}" "${APP_PATH}" "${CONFIG_DIR}"
  gp_secure_config_permissions
  gp_migrate_checkout_settings "${APP_PATH}" || true
  gp_migrate_checkout_settings "${LEGACY_DIR}" || true
}

# Read a regular file without following a symlink swapped in underneath.
gp_read_nofollow() {
  local path="$1"
  python3 - "$path" <<'PY'
import os, sys
path = sys.argv[1]
try:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
except OSError:
    sys.exit(1)
with os.fdopen(fd, "rb") as handle:
    sys.stdout.buffer.write(handle.read())
PY
}

gp_settings_file() {
  if gp_is_root || [[ -z "${1:-}" ]]; then
    printf '%s/settings.local' "$(gp_state_dir)"
    return 0
  fi
  printf '%s/settings.local' "$1"
}

# Copy one checkout settings.local into the root-owned state dir. Validate
# the bytes first. Do not follow a symlink, and do not chmod or chown the
# checkout path. A file already in the state dir wins.
gp_migrate_checkout_settings() {
  local dir="$1"
  local old dest body
  gp_is_root || return 0
  [[ -n "$dir" && -d "$dir" && ! -L "$dir" ]] || return 0
  old="${dir}/settings.local"
  dest="$(gp_settings_file)"
  if [[ -e "$dest" || -L "$dest" ]]; then
    return 0
  fi
  if [[ -L "$old" ]]; then
    warn "Ignoring ${old}: it is a symlink and was not migrated."
    return 0
  fi
  [[ -f "$old" ]] || return 0
  if ! body="$(gp_read_nofollow "$old")"; then
    warn "Ignoring ${old}: it could not be read without following a symlink."
    return 0
  fi
  # Literal $( and backticks are refused in settings.local.
  # shellcheck disable=SC2016
  case "$body" in
    *'$('*|*'`'*)
      warn "Ignoring ${old}: unsafe contents were not migrated."
      return 0
      ;;
  esac
  gp_ensure_state_dir || return 1
  printf '%s' "$body" | gp_write_file_nofollow "$dest" 644
  log "Moved settings to ${dest}. The checkout copy was left unchanged."
}

# Create settings.local when it is missing. Never overwrite a live value.
# Root writes only under /var/lib/guest-portal. A non-root caller (the test
# suite) may pass a private directory.
gp_ensure_settings_local() {
  local dir="$1"
  local file body
  gp_valid_install_dir "$dir" || return 0
  if gp_is_root; then
    gp_migrate_checkout_settings "$dir" || return 1
    file="$(gp_settings_file)"
    gp_ensure_state_dir || return 1
    if [[ -L "$file" || -L "$(dirname "$file")" ]]; then
      log "Refusing to write ${file}: the path or its parent is a symlink."
      return 1
    fi
    if [[ -f "$file" ]] && grep -qE '^[[:space:]]*GUEST_PORTAL_DIR=' "$file" 2>/dev/null; then
      return 0
    fi
  else
    if [[ -L "$dir" ]]; then
      log "Refusing to write ${dir}/settings.local: the directory is a symlink."
      return 1
    fi
    [[ -d "$dir" ]] || return 0
    file="$(gp_settings_file "$dir")"
    if [[ -L "$file" ]]; then
      log "Refusing to write ${file}: it is a symlink."
      return 1
    fi
    if [[ -e "$file" && ! -f "$file" ]]; then
      log "Refusing to write ${file}: not a regular file."
      return 1
    fi
    if [[ -f "$file" ]] && grep -qE '^[[:space:]]*GUEST_PORTAL_DIR=' "$file" 2>/dev/null; then
      return 0
    fi
  fi
  if [[ -f "$file" ]]; then
    body="$(gp_read_nofollow "$file")"$'\n'"GUEST_PORTAL_DIR=${dir}"
  else
    body="# Local Guest Portal settings. This file is not committed.
# Set GUEST_PORTAL_MOTD=0 to hide the login message.
GUEST_PORTAL_DIR=${dir}
GUEST_PORTAL_MOTD=1"
  fi
  printf '%s\n' "$body" | gp_write_file_nofollow "$file" 644
}

# Root-owned bare mirror. The service user cannot move its refs.
gp_source_mirror_dir() {
  printf '%s' /var/lib/guest-portal/source.git
}

gp_state_dir() {
  printf '%s' /var/lib/guest-portal
}

gp_source_conf() {
  printf '%s/source.conf' "$(gp_state_dir)"
}

gp_legacy_source_conf() {
  printf '%s' /etc/guest-portal/source.conf
}

# Root-owned host allowlist. One host per line. github.com is always allowed.
# source-hosts adds hosts; it does not replace github.com. A file that exists
# and is not root-locked is not trusted, so extra hosts in it are refused.
gp_source_host_allowed() {
  local host="$1"
  local file line found=0
  host="${host,,}"
  [[ "$host" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || return 1
  if ! gp_is_root; then
    [[ "$host" == "github.com" ]]
    return
  fi
  if [[ "$host" == "github.com" ]]; then
    return 0
  fi
  file="$(gp_state_dir)/source-hosts"
  if [[ ! -e "$file" && ! -L "$file" ]]; then
    return 1
  fi
  if [[ -L "$file" || -L "$(dirname "$file")" || ! -f "$file" ]]; then
    warn "Refusing source host list ${file}: it is a symlink or not a regular file."
    return 1
  fi
  if ! gp_file_is_root_locked "$file"; then
    warn "Refusing source host list ${file}: it is not a root-owned locked file."
    return 1
  fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"
    line="${line//[[:space:]]/}"
    [[ -n "$line" ]] || continue
    if [[ "${line,,}" == "$host" ]]; then
      found=1
    fi
  done < "$file"
  [[ "$found" -eq 1 ]]
}

# https only. No userinfo, no query, no fragment, no shell metacharacters,
# no absolute path, no file URL, no ".." path segment. The host must be on
# the allowlist.
gp_valid_source_url() {
  local url="$1"
  local host path segment
  local -a segments=()
  # The character class below also rejects shell metacharacters, userinfo, and spaces.
  case "$url" in
    *'?'*|*'#'*|file://*|/*) return 1 ;;
  esac
  [[ "$url" =~ ^https://([A-Za-z0-9][A-Za-z0-9.-]*)(:[0-9]{1,5})?(/[A-Za-z0-9._/-]+)?$ ]] || return 1
  host="${BASH_REMATCH[1]}"
  path="${BASH_REMATCH[3]:-}"
  IFS='/' read -r -a segments <<< "${path#/}"
  for segment in "${segments[@]}"; do
    [[ "$segment" == ".." ]] && return 1
  done
  gp_source_host_allowed "$host"
}

gp_valid_branch() {
  local branch="$1"
  [[ "$branch" =~ ^[A-Za-z0-9._/][A-Za-z0-9._/-]*$ ]] || return 1
  [[ "$branch" != *..* ]] || return 1
  return 0
}

# git prints the upstream as origin/main. Drop that prefix only when a remote
# named origin exists. Any other remote prefix is refused. release/1.4 is a
# real branch name and is kept.
gp_normalize_source_branch() {
  local branch="$1"
  local repo="${2:-}"
  local prefix
  if [[ "$branch" == origin/* ]]; then
    if [[ -n "$repo" && -e "${repo}/.git" ]] && gp_git "$repo" remote 2>/dev/null | grep -Fxq -- origin; then
      printf '%s' "${branch#origin/}"
      return 0
    fi
    warn "Refusing branch '${branch}': there is no remote named origin. Pass the bare branch name."
    return 1
  fi
  prefix="${branch%%/*}"
  if [[ "$prefix" != "$branch" && -n "$repo" && -e "${repo}/.git" ]]; then
    if gp_git "$repo" remote 2>/dev/null | grep -Fxq -- "$prefix"; then
      warn "Refusing branch '${branch}': '${prefix}' is a git remote in the checkout. Pass the bare branch name, for example main."
      return 1
    fi
  fi
  printf '%s' "$branch"
}

# Read url then branch from the root-owned record.
gp_read_recorded_source() {
  local file url branch
  file="$(gp_source_conf)"
  [[ -f "$file" && ! -L "$file" && ! -L "$(dirname "$file")" ]] || return 1
  if gp_is_root && ! gp_file_is_root_locked "$file"; then
    warn "Refusing to read ${file}: it is not a root-owned locked file."
    return 1
  fi
  url="$(grep -E '^url=' "$file" | tail -n 1 || true)"
  url="${url#url=}"
  branch="$(grep -E '^branch=' "$file" | tail -n 1 || true)"
  branch="${branch#branch=}"
  gp_valid_source_url "$url" || return 1
  gp_valid_branch "$branch" || return 1
  printf '%s\n%s\n' "$url" "$branch"
}

# Create /var/lib/guest-portal as root:root 0755. Refuses a symlink.
gp_ensure_state_dir() {
  local dir
  dir="$(gp_state_dir)"
  if [[ -L "$dir" ]] || [[ -e "$dir" && ! -d "$dir" ]]; then
    warn "Refusing to use ${dir}: it is a symlink or not a directory."
    return 1
  fi
  if gp_is_root; then
    install -d -o root -g root -m 0755 "$dir"
  else
    mkdir -p "$dir"
  fi
}

gp_write_source_conf() {
  local url="$1"
  local branch="$2"
  local file body
  gp_valid_source_url "$url" || { warn "Refusing source URL."; return 1; }
  gp_valid_branch "$branch" || { warn "Refusing source branch."; return 1; }
  file="$(gp_source_conf)"
  if [[ -L "$(gp_state_dir)" || -L "$file" ]]; then
    warn "Refusing to write ${file}: the path or its parent is a symlink."
    return 1
  fi
  gp_ensure_state_dir || return 1
  body="url=${url}
branch=${branch}"
  printf '%s\n' "$body" | gp_write_file_nofollow "$file" 600
}

# 1.3.2 never wrote /etc/guest-portal/source.conf, and the service user owns
# that directory. A file there is never read or adopted. Warn so it gets noticed.
gp_warn_legacy_source_conf() {
  local legacy
  legacy="$(gp_legacy_source_conf)"
  if [[ -e "$legacy" || -L "$legacy" ]]; then
    warn "Ignoring ${legacy}: it is not a trusted source. Run: updateguest set-source <url> <branch>"
  fi
  return 0
}

# True only before anything was installed: no record, no mirror, and no
# Guest Portal admin command yet.
gp_is_first_setup() {
  [[ ! -e "$(gp_source_conf)" && ! -L "$(gp_source_conf)" ]] || return 1
  [[ ! -e "$(gp_source_mirror_dir)" && ! -L "$(gp_source_mirror_dir)" ]] || return 1
  [[ ! -e /usr/local/bin/updateguest && ! -L /usr/local/bin/updateguest ]]
}

# Literal remote.origin.url from the git dir. Does not apply insteadOf, and
# does not follow a .git symlink or gitfile.
gp_checkout_origin_url() {
  local repo="$1"
  [[ -d "${repo}/.git" && ! -L "${repo}/.git" ]] || return 1
  gp_git_clean -c "safe.directory=${repo}" --git-dir="${repo}/.git" config --local --get remote.origin.url
}

# Bare upstream branch. Refuses a detached HEAD. Strips the remote only after
# confirming that remote exists in the git dir.
gp_read_checkout_upstream() {
  local repo="$1"
  local head remote merge
  [[ -d "${repo}/.git" && ! -L "${repo}/.git" ]] || return 1
  if ! head="$(gp_git_clean -c "safe.directory=${repo}" --git-dir="${repo}/.git" symbolic-ref --short HEAD 2>/dev/null)"; then
    warn "Refusing to read the upstream branch: HEAD is detached. Check out a branch first."
    return 1
  fi
  remote="$(gp_git_clean -c "safe.directory=${repo}" --git-dir="${repo}/.git" config --local --get "branch.${head}.remote" 2>/dev/null || true)"
  merge="$(gp_git_clean -c "safe.directory=${repo}" --git-dir="${repo}/.git" config --local --get "branch.${head}.merge" 2>/dev/null || true)"
  merge="${merge#refs/heads/}"
  if [[ -z "$remote" || -z "$merge" || "$merge" == refs/* ]]; then
    warn "Refusing to read the upstream branch: ${head} has no upstream."
    return 1
  fi
  if ! gp_git_clean -c "safe.directory=${repo}" --git-dir="${repo}/.git" config --local --get "remote.${remote}.url" >/dev/null 2>&1; then
    warn "Refusing to read the upstream branch: remote ${remote} does not exist."
    return 1
  fi
  printf '%s' "$merge"
}

# Record the checkout origin at first setup only. On an existing install a
# missing record is never re-created from the checkout: the service user owns
# the checkout, so its origin is not evidence of where root should install from.
gp_record_source_first_setup() {
  local repo="$1"
  local url branch
  if ! gp_is_first_setup; then
    warn "Not recording a source: this is not a first setup. Run: updateguest set-source <url> <branch>"
    return 0
  fi
  if ! url="$(gp_checkout_origin_url "$repo" 2>/dev/null)"; then
    warn "Not recording a source: the checkout origin could not be read."
    return 1
  fi
  if ! branch="$(gp_read_checkout_upstream "$repo")"; then
    return 1
  fi
  gp_write_source_conf "$url" "$branch"
}

# 0 when the checkout origin URL matches the recorded URL.
gp_checkout_matches_recorded_source() {
  local repo="$1"
  local recorded checkout
  if ! recorded="$(gp_read_recorded_source | head -n 1)"; then
    warn "Refusing to update: no recorded source. Run: updateguest set-source <url> <branch>"
    return 1
  fi
  checkout="$(gp_checkout_origin_url "$repo" 2>/dev/null || true)"
  if [[ "$checkout" != "$recorded" ]]; then
    warn "Refusing to update: the checkout origin does not match the recorded source in /var/lib/guest-portal/source.conf."
    warn "Run: updateguest set-source <url> <branch>"
    return 1
  fi
  return 0
}

# Recreate a missing, empty, or damaged mirror. Never follow a symlink.
gp_ensure_source_mirror() {
  local mirror parent bare owner mode
  mirror="$(gp_source_mirror_dir)"
  parent="$(dirname "$mirror")"
  if [[ -L "$mirror" || -L "$parent" ]]; then
    warn "Refusing to use ${mirror}: the path or its parent is a symlink."
    return 1
  fi
  if [[ -e "$mirror" && ! -d "$mirror" ]]; then
    rm -f "$mirror"
  fi
  if [[ -d "$mirror" ]]; then
    bare="$(gp_git_clean --git-dir="$mirror" rev-parse --is-bare-repository 2>/dev/null || true)"
    owner="$(stat -c '%u' "$mirror" 2>/dev/null || echo 1)"
    mode="$(stat -c '%a' "$mirror" 2>/dev/null || echo 777)"
    if [[ "$bare" != "true" || "$owner" != "0" || $((8#$mode & 022)) -ne 0 ]]; then
      rm -rf "$mirror"
    fi
  fi
  if [[ ! -d "$mirror" ]]; then
    install -d -o root -g root -m 0755 "$parent"
    gp_git_clean init --bare -q "$mirror"
  fi
  # A planted url.*.insteadOf in the mirror config would redirect the fetch.
  # Rewrite the config from git init so only git's own bare-repo keys remain.
  if [[ -L "${mirror}/config" ]]; then
    rm -f "${mirror}/config"
  fi
  rm -f "${mirror}/config"
  gp_git_clean init --bare -q "$mirror"
  chown -R root:root "$mirror"
  chmod 755 "$mirror"
}

# ls-remote of a local path still checks safe.directory. Pass only that path.
# It runs from / so no checkout config (insteadOf, http.proxy) can apply.
gp_ls_remote_sha() {
  local url="$1"
  local branch="$2"
  (
    cd / || exit 1
    if [[ "$url" == /* ]]; then
      gp_git_clean -c "safe.directory=${url}" ls-remote "$url" "refs/heads/${branch}"
    else
      gp_git_clean ls-remote "$url" "refs/heads/${branch}"
    fi
  )
}

# Stdout is only the SHA. Warnings go to stderr.
gp_fetch_verified_sha() {
  local repo="$1"
  local recorded_url recorded_branch remote_sha mirror sha
  if ! gp_checkout_matches_recorded_source "$repo"; then
    return 1
  fi
  recorded_url="$(gp_read_recorded_source | head -n 1)"
  recorded_branch="$(gp_read_recorded_source | tail -n 1)"
  remote_sha="$(gp_ls_remote_sha "$recorded_url" "$recorded_branch" 2>/dev/null | awk 'NR==1 { print $1 }' || true)"
  if [[ ! "$remote_sha" =~ ^[0-9a-f]{40}$ ]]; then
    warn "Warning: could not read the recorded branch from the recorded source."
    return 1
  fi
  gp_ensure_source_mirror || return 1
  mirror="$(gp_source_mirror_dir)"
  if [[ "$recorded_url" == /* ]]; then
    if ! gp_git_clean -c "safe.directory=${recorded_url}" --git-dir="$mirror" fetch --no-tags -q "$recorded_url" "+refs/heads/${recorded_branch}:refs/heads/${recorded_branch}"; then
      warn "Warning: verified fetch from the recorded source failed."
      return 1
    fi
  elif ! gp_git_clean --git-dir="$mirror" fetch --no-tags -q "$recorded_url" "+refs/heads/${recorded_branch}:refs/heads/${recorded_branch}"; then
    warn "Warning: verified fetch from the recorded source failed."
    return 1
  fi
  sha="$(gp_git_clean --git-dir="$mirror" rev-parse "refs/heads/${recorded_branch}" 2>/dev/null || true)"
  if [[ "$sha" != "$remote_sha" ]]; then
    warn "Warning: fetched ref does not match the recorded source."
    return 1
  fi
  printf '%s' "$sha"
}

# Install one path from an already fetched SHA. Does not fetch again.
gp_install_verified_blob() {
  local sha="$1"
  local relpath="$2"
  local dest="$3"
  local mode="$4"
  local tmp
  tmp="$(mktemp "$(dirname "$(gp_source_mirror_dir)")/stage.XXXXXX")"
  if ! gp_git_clean --git-dir="$(gp_source_mirror_dir)" show "${sha}:${relpath}" > "$tmp"; then
    rm -f "$tmp"
    warn "Warning: ${relpath} is not in the verified commit."
    return 1
  fi
  if [[ ! -s "$tmp" ]]; then
    rm -f "$tmp"
    return 1
  fi
  chmod 644 "$tmp"
  chown root:root "$tmp"
  if [[ -e "$dest" && "$tmp" -ef "$dest" ]]; then
    rm -f "$tmp"
    return 0
  fi
  gp_install_root_copy "$tmp" "$dest" "$mode"
  local rc=$?
  rm -f "$tmp"
  return "$rc"
}

# Install or refresh the admin command and the login message. Idempotent.
# The installed command is never the copy source. A same-file copy is skipped.
# Failure is a warning for the caller, which must still restart the service.
# Root installs blobs from one verified fetch of the recorded source, not
# from the working tree, the checkout's .git, or the checkout's origin URL.
# There is no checkout fallback. Never installs
# a command named update.
gp_install_admin_surfaces() {
  local dir failed=0 sha
  dir="${APP_PATH:-}"
  if [[ -z "$dir" ]]; then
    dir="$(gp_configured_install_dir)"
  fi
  if ! gp_is_root; then
    log "Refusing to install the admin command: it must run as root."
    return 1
  fi
  if [[ ! -e "${dir}/.git" ]]; then
    log "Warning: ${dir} is not a git checkout. Nothing was installed."
    failed=1
  elif ! sha="$(gp_fetch_verified_sha "$dir")" || [[ ! "$sha" =~ ^[0-9a-f]{40}$ ]]; then
    failed=1
  else
    gp_install_verified_blob "$sha" "scripts/updateguest.sh" /usr/local/bin/updateguest 755 || failed=1
    gp_install_verified_blob "$sha" "scripts/motd/guest-portal-motd" /etc/update-motd.d/90-guest-portal 755 || failed=1
    gp_install_verified_blob "$sha" "scripts/motd/guest-portal-profile.sh" /etc/profile.d/guest-portal-motd.sh 644 || failed=1
  fi
  gp_ensure_settings_local "$dir" || failed=1
  if [[ "$failed" -ne 0 ]]; then
    log "Warning: the admin command or login message was not fully refreshed."
  fi
  return "$failed"
}

gp_remove_admin_surfaces() {
  local cache
  gp_remove_managed_file /usr/local/bin/updateguest
  gp_remove_managed_file /etc/update-motd.d/90-guest-portal
  gp_remove_managed_file /etc/profile.d/guest-portal-motd.sh
  cache="$(gp_update_cache_file)"
  rm -f "$cache" 2>/dev/null || true
  return 0
}

# Write yes/no/unknown for the login message. Network only happens here,
# during status and update, never at login. Errors stay off the terminal
# so a remote URL cannot leak into the output.
gp_refresh_update_cache() {
  local dir cache state local_sha remote_sha now tmp cache_dir
  local recorded_url="" recorded_branch=""
  dir="${APP_PATH:-}"
  if [[ -z "$dir" ]]; then
    dir="$(gp_configured_install_dir)"
  fi
  state="unknown"
  local_sha=""
  remote_sha=""
  if [[ -e "${dir}/.git" ]]; then
    local_sha="$(gp_git "$dir" rev-parse HEAD 2>/dev/null || true)"
    if recorded_url="$(gp_read_recorded_source | head -n 1)"; then
      recorded_branch="$(gp_read_recorded_source | tail -n 1)"
      remote_sha="$(gp_ls_remote_sha "$recorded_url" "$recorded_branch" 2>/dev/null | awk 'NR==1 { print $1 }' || true)"
    fi
    if [[ "$local_sha" =~ ^[0-9a-f]{40}$ && "$remote_sha" =~ ^[0-9a-f]{40}$ ]]; then
      if [[ "$local_sha" == "$remote_sha" ]]; then
        state="no"
      else
        state="yes"
      fi
    fi
  fi
  cache="$(gp_update_cache_file)"
  cache_dir="$(dirname "$cache")"
  if gp_path_or_parent_is_symlink "$cache"; then
    log "Refusing to write ${cache}: the path or its parent is a symlink."
    return 1
  fi
  if [[ -e "$cache_dir" && ! -d "$cache_dir" ]]; then
    log "Refusing to write ${cache}: parent is not a directory."
    return 1
  fi
  if [[ ! -d "$cache_dir" ]]; then
    mkdir -p "$cache_dir" || return 1
  fi
  if gp_path_or_parent_is_symlink "$cache"; then
    log "Refusing to write ${cache}: the path or its parent is a symlink."
    return 1
  fi
  now="$(date +%s)"
  printf 'state=%s\nchecked_epoch=%s\n' "$state" "$now" | gp_write_file_nofollow "$cache" 644
}

gp_cached_update_state() {
  local cache line state
  cache="$(gp_update_cache_file)"
  state="unknown"
  if [[ -f "$cache" ]]; then
    line="$(grep -E '^state=(yes|no|unknown)$' "$cache" 2>/dev/null | tail -n 1 || true)"
    if [[ -n "$line" ]]; then
      state="${line#state=}"
    fi
  fi
  printf '%s' "$state"
}

# Not root: say so, then re-exec the same arguments through sudo.
# GUEST_PORTAL_SUDO_REEXEC stops a second hop if sudo did not raise privileges.
gp_reexec_as_root() {
  local sudo_bin
  if [[ "${EUID}" -eq 0 ]]; then
    return 0
  fi
  if [[ "${GUEST_PORTAL_SUDO_REEXEC:-}" == "1" ]]; then
    log "Error: updateguest must be run as root inside the Guest Portal container."
    exit 1
  fi
  log "Guest Portal admin needs root. Re-running with sudo..."
  sudo_bin="sudo"
  if [[ ! -x "$sudo_bin" ]] && ! command -v "$sudo_bin" >/dev/null 2>&1; then
    log "Guest Portal admin needs root. sudo was not found; run this command as root."
    exit 1
  fi
  exec "$sudo_bin" -- env GUEST_PORTAL_SUDO_REEXEC=1 "$0" "$@"
}

gp_args_request_help() {
  case "${1:-}" in
    -h|--help|help) return 0 ;;
  esac
  case "${2:-}" in
    -h|--help) return 0 ;;
  esac
  return 1
}

run_as_app_user() {
  # Whitelist is empty unless the caller set these for password hashing.
  su --whitelist-environment=ADMIN_PASS,APP_PATH,NODE_BIN -s /bin/bash -c "$1" "${APP_USER}"
}

# Absolute node binary, resolved by root. Refuses a group-writable or
# non-root path so the service user cannot choose what root executes.
gp_root_node_bin() {
  local bin resolved owner mode
  bin="$(command -v node 2>/dev/null || true)"
  [[ -n "$bin" ]] || return 1
  resolved="$(readlink -f "$bin" 2>/dev/null || true)"
  [[ "$resolved" =~ ^/[A-Za-z0-9._/-]+$ ]] || return 1
  [[ -f "$resolved" && ! -L "$resolved" ]] || return 1
  owner="$(stat -c '%u' "$resolved" 2>/dev/null || echo 1)"
  mode="$(stat -c '%a' "$resolved" 2>/dev/null || echo 666)"
  [[ "$owner" == "0" && $((8#$mode & 022)) -eq 0 ]] || return 1
  printf '%s' "$resolved"
}

ensure_git_safe_directory() {
  local app_path="$1"
  run_as_app_user "git config --global --add safe.directory '${app_path}'" 2>/dev/null || true
}

# npm install rewrites package-lock.json when the container's npm differs from
# the one that committed it. Curl bootstrap can also drop installer scripts
# into the checkout. Either change blocks the next fast-forward.
KNOWN_CHECKOUT_DRIFT=(
  "scripts/updateguest.sh"
  "scripts/setup-prompts.sh"
  "scripts/setup-container.sh"
  "package-lock.json"
)

restore_checkout_path() {
  local path="$1"
  run_as_app_user "cd '${APP_PATH}' && if git ls-files --error-unmatch '${path}' >/dev/null 2>&1; then git checkout -- '${path}'; elif [[ -e '${path}' ]]; then rm -rf '${path}'; fi" || true
}

discard_known_checkout_drift() {
  local path status_line
  for path in "${KNOWN_CHECKOUT_DRIFT[@]}"; do
    status_line="$(run_as_app_user "cd '${APP_PATH}' && git status --porcelain -- '${path}'" || true)"
    if [[ -n "${status_line}" ]]; then
      log "Discarding local changes to ${path} so git pull can fast-forward..."
      restore_checkout_path "$path"
    fi
  done
}

discard_blocking_checkout_changes() {
  # Guest data lives in /etc/guest-portal and under gitignored uploads/.
  run_as_app_user "cd '${APP_PATH}' && git checkout -- ." || true
  # settings.local is the untracked live-values file. git clean must keep it.
  run_as_app_user "cd '${APP_PATH}' && git clean -fd -e uploads -e settings.local" || true
  discard_known_checkout_drift
}

pull_output_is_local_block() {
  local err_file="$1"
  grep -Eq 'would be overwritten|Please commit your changes or stash|Please move or remove them' "$err_file"
}

pull_ff_only() {
  local err_file status
  err_file="$(mktemp)"
  status=0
  run_as_app_user "cd '${APP_PATH}' && timeout 30 git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=20 -c core.fsmonitor=false -c core.sshCommand=ssh -c core.hooksPath=/dev/null -c protocol.ext.allow=never pull --ff-only" 2>"$err_file" || status=$?
  if [[ -s "$err_file" ]]; then
    # Git's own text can contain the remote URL. Do not print it.
    log "Warning: git reported an error. The remote response was discarded."
  fi
  if [[ "$status" -eq 0 ]]; then
    rm -f "$err_file"
    return 0
  fi
  if pull_output_is_local_block "$err_file"; then
    rm -f "$err_file"
    return 10
  fi
  rm -f "$err_file"
  return "$status"
}

# Remove deploy.* directories left under the state dir, and the doubled
# path older builds wrote under the checkout (/opt/guest-portal/var/lib/...).
gp_remove_deploy_dirs() {
  local root="$1"
  local stray
  [[ -d "$root" && ! -L "$root" ]] || return 0
  while IFS= read -r stray; do
    [[ -n "$stray" ]] || continue
    if [[ -L "$stray" ]]; then
      rm -f -- "$stray"
    elif [[ -d "$stray" ]]; then
      rm -rf -- "$stray"
    fi
  done < <(find "$root" -mindepth 1 -maxdepth 1 -name 'deploy.*' -print)
}

gp_cleanup_stray_deploy_dirs() {
  local root parent
  gp_remove_deploy_dirs "$(gp_state_dir)"
  [[ -n "${APP_PATH:-}" && -d "${APP_PATH}" && ! -L "${APP_PATH}" ]] || return 0
  root="${APP_PATH}/var/lib/guest-portal"
  [[ -d "$root" && ! -L "$root" && ! -L "${APP_PATH}/var" && ! -L "${APP_PATH}/var/lib" ]] || return 0
  gp_remove_deploy_dirs "$root"
  parent="$root"
  while [[ "$parent" == "${APP_PATH}/var"* && "$parent" != "$APP_PATH" ]]; do
    rmdir "$parent" 2>/dev/null || break
    parent="$(dirname "$parent")"
  done
}

# Drop tracked files that are in HEAD and absent from the verified commit.
# uploads, node_modules, and .git stay. Symlinks are removed, not followed.
gp_remove_upstream_deleted_files() {
  local sha="$1"
  local gitdir="${APP_PATH}/.git"
  local old new path dest parent
  [[ -d "$gitdir" && ! -L "$gitdir" ]] || return 1
  old="$(mktemp)"
  new="$(mktemp)"
  # -z keeps names that contain newlines or non-ASCII bytes intact.
  if ! gp_git_clean -c "safe.directory=${APP_PATH}" --git-dir="$gitdir" ls-tree -r -z --name-only HEAD >"$old"; then
    rm -f "$old" "$new"
    return 1
  fi
  if ! gp_git_clean --git-dir="$(gp_source_mirror_dir)" ls-tree -r -z --name-only "$sha" >"$new"; then
    rm -f "$old" "$new"
    return 1
  fi
  # The loop reads the old tree list; cleanup happens after the redirect ends.
  # shellcheck disable=SC2094
  while IFS= read -r -d '' path || [[ -n "$path" ]]; do
    [[ -n "$path" ]] || continue
    case "$path" in
      uploads|uploads/*|node_modules|node_modules/*|.git|.git/*|settings.local) continue ;;
      ..|../*|*/..|*/../*) continue ;;
    esac
    if grep -Fzxq -- "$path" "$new"; then
      continue
    fi
    dest="${APP_PATH}/${path}"
    case "$dest" in
      "${APP_PATH}/"*) ;;
      *)
        # Temp lists are removed after this refusal; the redirect still holds $old.
        # shellcheck disable=SC2094
        rm -f "$old" "$new"
        return 1
        ;;
    esac
    if [[ -L "$dest" || -f "$dest" ]]; then
      # shellcheck disable=SC2094
      rm -f -- "$dest" || { rm -f "$old" "$new"; return 1; }
    fi
    parent="$(dirname "$dest")"
    while [[ "$parent" == "${APP_PATH}/"* && "$parent" != "$APP_PATH" ]]; do
      rmdir "$parent" 2>/dev/null || break
      parent="$(dirname "$parent")"
    done
  done < "$old"
  rm -f "$old" "$new"
}

# Point the checkout's HEAD and index at the verified commit. Does not check
# files out again (the archive copy already did) so smudge filters stay off.
gp_point_checkout_at_sha() {
  local sha="$1"
  local gitdir="${APP_PATH}/.git"
  local mirror
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || return 1
  [[ -d "$gitdir" && ! -L "$gitdir" ]] || return 1
  mirror="$(gp_source_mirror_dir)"
  [[ -d "$mirror" && ! -L "$mirror" ]] || return 1
  # The checkout does not have the new objects yet. Import that one commit
  # from the root mirror, then point HEAD and the index at it. No checkout
  # of file contents, so smudge filters stay off.
  # The mirror is a local directory. Allow the file transport for this one
  # fetch only. The path is the root-owned mirror, not a URL from the checkout.
  gp_git_clean -c "safe.directory=${APP_PATH}" -c "safe.directory=${mirror}" -c protocol.file.allow=always --git-dir="$gitdir" fetch --no-tags -q "$mirror" "+${sha}:refs/guest-portal/verified" || return 1
  gp_git_clean -c "safe.directory=${APP_PATH}" --git-dir="$gitdir" read-tree "$sha" || return 1
  gp_git_clean -c "safe.directory=${APP_PATH}" --git-dir="$gitdir" update-ref HEAD "$sha" || return 1
  gp_git_clean -c "safe.directory=${APP_PATH}" --git-dir="$gitdir" update-ref -d refs/guest-portal/verified
}

# True when file's SHA-256 is the hash MANIFEST.md records for relpath.
gp_manifest_blob_ok() {
  local file="$1"
  local relpath="$2"
  local manifest="$3"
  local line expect got needle
  [[ -f "$file" && ! -L "$file" && -f "$manifest" && ! -L "$manifest" ]] || return 1
  # The manifest row is matched as a literal `| `path` |` cell.
  # shellcheck disable=SC2016
  needle="$(printf '| `%s` |' "$relpath")"
  line="$(grep -F -- "$needle" "$manifest" | head -n 1 || true)"
  [[ -n "$line" ]] || return 1
  # Backticks in the sed script are literal MANIFEST.md markup.
  # shellcheck disable=SC2016
  expect="$(printf '%s\n' "$line" | sed -n 's/.*`\([0-9a-f]\{64\}\)`.*/\1/p')"
  [[ "$expect" =~ ^[0-9a-f]{64}$ ]] || return 1
  got="$(sha256sum "$file" | awk 'NR==1 { print $1 }')"
  [[ "$got" == "$expect" ]]
}

# Replace the app tree from the root-owned mirror. git archive does not run
# smudge filters or insteadOf. uploads, node_modules, and .git are left in
# place. A symlink at the destination is removed, not followed. Any copy
# error fails the deploy. HEAD moves to the verified commit.
gp_deploy_verified_tree() {
  local sha mirror stage rel dest parent list copy_failed
  if [[ "$DRY_RUN" == "true" ]]; then
    log "[dry-run] Deploying the verified tree from the recorded source..."
    return 0
  fi
  gp_cleanup_stray_deploy_dirs
  if ! sha="$(gp_fetch_verified_sha "${APP_PATH}")"; then
    log "Error: the verified tree was not fetched."
    return 1
  fi
  mirror="$(gp_source_mirror_dir)"
  if [[ -L "$mirror" || ! -d "$mirror" ]]; then
    log "Error: the verified mirror is missing."
    return 1
  fi
  if [[ -L "$(gp_state_dir)" ]]; then
    log "Error: refusing to deploy through a symlinked state directory."
    return 1
  fi
  if gp_is_root; then
    install -d -o root -g root -m 0755 "$(gp_state_dir)"
  else
    mkdir -p "$(gp_state_dir)"
  fi
  stage="$(mktemp -d "$(gp_state_dir)/deploy.XXXXXX")"
  if ! gp_git_clean --git-dir="$mirror" archive "$sha" | tar -C "$stage" -xf -; then
    rm -rf "$stage"
    log "Error: could not export the verified tree."
    return 1
  fi
  list="$(mktemp)"
  if ! find "$stage" -mindepth 1 -printf '%P\0' >"$list"; then
    rm -rf "$stage"
    rm -f "$list"
    log "Error: could not list the verified tree."
    return 1
  fi
  copy_failed=0
  while IFS= read -r -d '' rel; do
    case "$rel" in
      ''|uploads|uploads/*|.git|.git/*|..|../*|*/..|*/../*) continue ;;
    esac
    dest="${APP_PATH}/${rel}"
    parent="$(dirname "$dest")"
    if [[ -L "$parent" ]]; then
      copy_failed=1
      log "Error: refusing to deploy ${dest}: a parent is a symlink."
      break
    fi
    if ! mkdir -p "$parent"; then
      copy_failed=1
      log "Error: could not create ${parent}."
      break
    fi
    if [[ -d "${stage}/${rel}" && ! -L "${stage}/${rel}" ]]; then
      if ! mkdir -p "$dest"; then
        copy_failed=1
        log "Error: could not create ${dest}."
        break
      fi
    else
      # A directory, fifo, or other non-file would make cp copy into it and
      # still exit 0. Only a regular file or a symlink may be replaced.
      if [[ -L "$dest" ]]; then
        rm -f "$dest"
      elif [[ -e "$dest" && ! -f "$dest" ]]; then
        copy_failed=1
        log "Error: refusing to deploy ${rel}: destination exists and is not a regular file or symlink."
        break
      fi
      if ! cp -P "${stage}/${rel}" "$dest"; then
        copy_failed=1
        log "Error: could not copy ${rel}."
        break
      fi
    fi
  done < "$list"
  rm -f "$list"
  rm -rf "$stage"
  if [[ "$copy_failed" -ne 0 ]]; then
    return 1
  fi
  if ! gp_remove_upstream_deleted_files "$sha"; then
    log "Error: could not remove files deleted upstream."
    return 1
  fi
  if ! gp_point_checkout_at_sha "$sha"; then
    log "Error: could not move HEAD to the verified commit."
    return 1
  fi
  log "Deployed the verified tree."
}

pull_latest_code() {
  local status
  if [[ "$DRY_RUN" == "true" ]]; then
    log "[dry-run] Pulling latest code..."
    return 0
  fi

  log "Pulling latest code..."
  discard_known_checkout_drift
  status=0
  pull_ff_only || status=$?
  if [[ "$status" -eq 0 ]]; then
    return 0
  fi
  if [[ "$status" -ne 10 ]]; then
    log "Error: git pull failed in ${APP_PATH}."
    exit "$status"
  fi

  log "Local checkout changes blocked git pull. Restoring tracked files and retrying..."
  run_as_app_user "cd '${APP_PATH}' && git status --porcelain --untracked-files=all" || true
  discard_blocking_checkout_changes
  status=0
  pull_ff_only || status=$?
  if [[ "$status" -ne 0 ]]; then
    log "Error: git pull --ff-only failed after restoring the checkout in ${APP_PATH}."
    exit "$status"
  fi
}

restore_generated_lockfile() {
  local status_line sha tmp dest stage
  if [[ "$DRY_RUN" == "true" ]]; then
    return 0
  fi
  status_line="$(run_as_app_user "cd '${APP_PATH}' && git status --porcelain -- package-lock.json" || true)"
  if [[ -z "${status_line}" ]]; then
    return 0
  fi
  log "Restoring package-lock.json after npm install..."
  # Root restores the blob of the current HEAD from the mirror. That is the
  # commit just deployed, and it does not run checkout filters or hooks.
  if gp_is_root && [[ -d "${APP_PATH}/.git" && ! -L "${APP_PATH}/.git" ]]; then
    sha="$(gp_git_clean -c "safe.directory=${APP_PATH}" --git-dir="${APP_PATH}/.git" rev-parse HEAD 2>/dev/null || true)"
    dest="${APP_PATH}/package-lock.json"
    if [[ "$sha" =~ ^[0-9a-f]{40}$ && -d "$(gp_source_mirror_dir)" && ! -L "$(gp_source_mirror_dir)" ]]; then
      tmp="$(mktemp)"
      if gp_git_clean --git-dir="$(gp_source_mirror_dir)" show "${sha}:package-lock.json" >"$tmp"; then
        if [[ -L "$(dirname "$dest")" ]]; then
          rm -f "$tmp"
          log "Error: refusing to restore package-lock.json through a symlink."
          return 1
        fi
        if [[ -L "$dest" ]]; then
          rm -f "$dest"
        fi
        stage="$(mktemp "${APP_PATH}/.package-lock.XXXXXX")"
        cat "$tmp" > "$stage"
        rm -f "$tmp"
        mv -T "$stage" "$dest"
        return 0
      fi
      rm -f "$tmp"
    fi
  fi
  restore_checkout_path "package-lock.json"
}

run_step() {
  local description="$1"
  shift
  if [[ "$DRY_RUN" == "true" ]]; then
    log "[dry-run] $description"
    log "          $*"
    return 0
  fi
  log "$description"
  "$@"
}

resolve_app_dir() {
  local configured
  configured="$(gp_configured_install_dir)"
  if [[ -e "${configured}/.git" ]]; then
    printf '%s' "$configured"
    return 0
  fi
  if [[ "$configured" != "$APP_DIR" && -e "${APP_DIR}/.git" ]]; then
    printf '%s' "$APP_DIR"
    return 0
  fi
  if [[ -e "${LEGACY_DIR}/.git" ]]; then
    printf '%s' "$LEGACY_DIR"
    return 0
  fi
  return 1
}

require_root() {
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    log "Error: updateguest must be run as root inside the Guest Portal container."
    exit 1
  fi
  gp_warn_legacy_source_conf
  gp_migrate_checkout_settings "$APP_DIR" || true
  gp_migrate_checkout_settings "$LEGACY_DIR" || true
}

require_app() {
  if ! APP_PATH="$(resolve_app_dir)"; then
    log "Error: no Guest Portal git checkout found at ${APP_DIR} or ${LEGACY_DIR}."
    log "Run setup.sh from the Proxmox host or clone the repository into ${APP_DIR}."
    exit 1
  fi
}

require_terminal() {
  if [[ -t 0 ]]; then
    return 0
  fi
  log "This action needs a terminal."
  log "From the Proxmox host: pct exec <ctid> -- updateguest update -y"
  exit 1
}

reset_action_flags() {
  DRY_RUN=false
  NO_RESTART=false
  ASSUME_YES=false
  TRUSTED_PROXY_ARG=""
}

# Accept one or more IPv4/IPv6 addresses or CIDRs. Reject catch-alls and
# prefixes shorter than /8 (IPv4) or /16 (IPv6). Prints the normalized list.
gp_normalize_trusted_proxy() {
  local raw="$1"
  TRUSTED_PROXY_RAW="$raw" node -e '
    const net = require("net");
    const raw = String(process.env.TRUSTED_PROXY_RAW || "");
    const parts = raw.split(",").map(part => part.trim()).filter(Boolean);
    if (!parts.length) {
      process.stderr.write("Enter at least one proxy address or CIDR.\n");
      process.exit(1);
    }
    function expandIpv6(address) {
      const halves = address.split("::");
      if (halves.length > 2) return null;
      const head = halves[0] ? halves[0].split(":") : [];
      const tail = halves.length === 2 && halves[1] ? halves[1].split(":") : [];
      if (head.some(part => !/^[0-9a-f]{1,4}$/i.test(part)) || tail.some(part => !/^[0-9a-f]{1,4}$/i.test(part))) return null;
      const missing = 8 - head.length - tail.length;
      if (halves.length === 1 && missing !== 0) return null;
      if (halves.length === 2 && missing < 0) return null;
      const words = (halves.length === 2 ? [...head, ...Array(missing).fill("0"), ...tail] : head).map(part => parseInt(part, 16));
      return words.length === 8 ? words : null;
    }
    function mappedCatchAll(address, prefix) {
      const words = expandIpv6(address.toLowerCase());
      if (!words || prefix > 96) return false;
      const masked = words.slice();
      let bits = prefix;
      for (let i = 0; i < 8; i++) {
        if (bits >= 16) { bits -= 16; continue; }
        if (bits <= 0) { masked[i] = 0; continue; }
        masked[i] = masked[i] & (0xffff << (16 - bits));
        bits = 0;
      }
      return masked[0] === 0 && masked[1] === 0 && masked[2] === 0 && masked[3] === 0 && masked[4] === 0 && masked[5] === 0xffff && masked[6] === 0 && masked[7] === 0;
    }
    const normalized = [];
    for (const part of parts) {
      const slash = part.lastIndexOf("/");
      const address = slash === -1 ? part : part.slice(0, slash);
      const prefixText = slash === -1 ? "" : part.slice(slash + 1);
      const family = net.isIP(address);
      if (!family) {
        process.stderr.write("Not an IPv4 or IPv6 address or CIDR: " + part + "\n");
        process.exit(1);
      }
      if (slash === -1) {
        normalized.push(address);
        continue;
      }
      if (!/^[0-9]+$/.test(prefixText)) {
        process.stderr.write("CIDR prefix must be a number: " + part + "\n");
        process.exit(1);
      }
      const prefix = Number(prefixText);
      const max = family === 4 ? 32 : 128;
      const min = family === 4 ? 8 : 16;
      if (prefix < 0 || prefix > max) {
        process.stderr.write("CIDR prefix is out of range: " + part + "\n");
        process.exit(1);
      }
      if (prefix < min) {
        process.stderr.write("Refusing a catch-all or too-short prefix: " + part + "\n");
        process.exit(1);
      }
      if (family === 6 && mappedCatchAll(address, prefix)) {
        process.stderr.write("Refusing a catch-all or too-short prefix: " + part + "\n");
        process.exit(1);
      }
      normalized.push(address + "/" + prefix);
    }
    process.stdout.write(normalized.join(","));
  '
}

gp_trusted_proxy_is_set() {
  local path
  path="$(config_file)"
  [[ -f "$path" ]] || return 1
  CONFIG_FILE="$path" node -e '
    const fs = require("fs");
    const config = JSON.parse(fs.readFileSync(process.env.CONFIG_FILE, "utf8"));
    const value = config && typeof config.trustedProxy === "string" ? config.trustedProxy.trim() : "";
    process.exit(value ? 0 : 1);
  '
}

gp_save_trusted_proxy() {
  local value="$1"
  local path json
  path="$(config_file)"
  if [[ -L "$path" || -L "${CONFIG_DIR}" ]]; then
    log "Refusing to write ${path}: the path or its parent is a symlink."
    return 1
  fi
  json="$(CONFIG_FILE="$path" TRUSTED_PROXY="$value" node -e '
    const fs = require("fs");
    const path = process.env.CONFIG_FILE;
    const st = fs.lstatSync(path);
    if (st.isSymbolicLink()) process.exit(2);
    const fd = fs.openSync(path, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW);
    const config = JSON.parse(fs.readFileSync(fd, "utf8"));
    fs.closeSync(fd);
    config.trustedProxy = process.env.TRUSTED_PROXY;
    process.stdout.write(JSON.stringify(config, null, 2) + "\n");
  ')" || return 1
  printf '%s' "$json" | gp_write_file_nofollow "$path" 600 "${APP_USER}:${APP_GROUP}"
}

gp_warn_trusted_proxy_loopback() {
  log "trustedProxy is not set, so Guest Portal trusts only loopback."
  log "Behind a reverse proxy on another host, admin access from the LAN may be locked out because every client looks like the proxy, rate limits apply to the proxy as one client, and Secure cookies or HTTPS detection may break."
  log "Set it later with: updateguest update --trusted-proxy <ip/cidr>"
  log "Or set trustedProxy in /etc/guest-portal/config.json to the proxy address or CIDR, then restart guest-portal."
}

gp_configure_trusted_proxy() {
  if gp_trusted_proxy_is_set; then
    return 0
  fi
  if [[ ! -f "$(config_file)" ]]; then
    return 0
  fi

  local normalized=""
  if [[ -n "${TRUSTED_PROXY_ARG}" ]]; then
    if ! normalized="$(gp_normalize_trusted_proxy "$TRUSTED_PROXY_ARG")"; then
      log "Error: --trusted-proxy was refused."
      return 1
    fi
    gp_save_trusted_proxy "$normalized"
    log "Saved trustedProxy ${normalized}."
    return 0
  fi

  if [[ "$DRY_RUN" == "true" ]]; then
    log "Dry run: trustedProxy is not set. An update would ask for the reverse proxy address, or keep loopback-only."
    return 0
  fi

  if [[ "$ASSUME_YES" == "true" || ! -t 0 || ! -t 1 ]]; then
    gp_warn_trusted_proxy_loopback
    return 0
  fi

  log "A reverse proxy on another host must be listed in trustedProxy so the client IP and HTTPS detection work."
  log "Enter the proxy IP or CIDR. Separate more than one with commas. Leave empty or type skip to keep loopback-only."
  local answer=""
  while true; do
    read -r -p "trustedProxy: " answer || answer=""
    if [[ -z "${answer// }" || "${answer,,}" == "skip" ]]; then
      gp_warn_trusted_proxy_loopback
      return 0
    fi
    if normalized="$(gp_normalize_trusted_proxy "$answer")"; then
      gp_save_trusted_proxy "$normalized"
      log "Saved trustedProxy ${normalized}. Restart guest-portal if this update does not restart it."
      return 0
    fi
    log "That value was refused. Use an IPv4 or IPv6 address or CIDR, not a catch-all."
  done
}

confirm_action() {
  local prompt="$1"
  if [[ "$ASSUME_YES" == "true" ]]; then
    return 0
  fi
  require_terminal
  local confirm
  read -r -p "${prompt} [y/N] " confirm
  [[ "${confirm,,}" == "y" ]]
}

config_file() {
  printf '%s/config.json' "${CONFIG_DIR}"
}

own_config_file() {
  local path="$1"
  chown "${APP_USER}:${APP_GROUP}" "${path}" 2>/dev/null || true
}

read_admin_user() {
  CONFIG_FILE="$(config_file)" node -e '
    var fs = require("fs");
    var path = process.env.CONFIG_FILE;
    if (!fs.existsSync(path)) process.exit(0);
    var config = JSON.parse(fs.readFileSync(path, "utf8"));
    process.stdout.write(config.adminUser || "");
  '
}

admin_account_state() {
  CONFIG_FILE="$(config_file)" node -e '
    var fs = require("fs");
    var path = process.env.CONFIG_FILE;
    if (!fs.existsSync(path)) {
      process.stdout.write("missing");
      process.exit(0);
    }
    var config = JSON.parse(fs.readFileSync(path, "utf8"));
    var hash = config.adminHash || "";
    if (!hash || hash === "<bcrypt_hash_placeholder>") process.stdout.write("unset");
    else process.stdout.write("configured");
  '
}

write_admin_account() {
  local username="$1"
  local hash="$2"
  local path json
  path="$(config_file)"
  mkdir -p "${CONFIG_DIR}"
  if [[ -L "$path" || -L "${CONFIG_DIR}" ]]; then
    log "Refusing to write ${path}: the path or its parent is a symlink."
    return 1
  fi
  json="$(CONFIG_FILE="$path" ADMIN_USER="$username" ADMIN_HASH="$hash" node -e '
    var fs = require("fs");
    var path = process.env.CONFIG_FILE;
    var config = {};
    if (fs.existsSync(path)) {
      var st = fs.lstatSync(path);
      if (st.isSymbolicLink()) process.exit(2);
      var flags = fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW;
      var fd = fs.openSync(path, flags);
      config = JSON.parse(fs.readFileSync(fd, "utf8"));
      fs.closeSync(fd);
    }
    config.adminUser = process.env.ADMIN_USER;
    config.adminHash = process.env.ADMIN_HASH;
    if (config.uploadDir === undefined) config.uploadDir = "";
    if (!config.sessionExpirationMinutes) config.sessionExpirationMinutes = 10;
    process.stdout.write(JSON.stringify(config, null, 2) + "\n");
  ')" || return 1
  printf '%s' "$json" | gp_write_file_nofollow "$path" 600 "${APP_USER}:${APP_GROUP}"
}

clear_admin_sessions() {
  local path="${CONFIG_DIR}/admin-sessions.json"
  mkdir -p "${CONFIG_DIR}"
  if [[ -L "$path" || -L "${CONFIG_DIR}" ]]; then
    log "Refusing to write ${path}: the path or its parent is a symlink."
    return 1
  fi
  printf '%s\n' '{}' | gp_write_file_nofollow "$path" 600 "${APP_USER}:${APP_GROUP}"
}

hash_admin_password() {
  local password="$1"
  local hash
  if [[ ! -d "${APP_PATH}/node_modules/bcrypt" || -L "${APP_PATH}/node_modules" || -L "${APP_PATH}/node_modules/bcrypt" ]]; then
    log "Error: bcrypt is not installed in ${APP_PATH}. Run: updateguest update -y"
    exit 1
  fi
  # Run as the service user, from /, with Node's path options cleared.
  # Only a bcrypt-shaped hash is accepted back.
  local node_bin
  node_bin="$(gp_root_node_bin)" || {
    log "Error: node is not a root-owned binary."
    exit 1
  }
  hash="$(
    cd /
    # Single quotes keep the remote env expansions for the service-user shell.
    # shellcheck disable=SC2016
    ADMIN_PASS="$password" APP_PATH="$APP_PATH" NODE_BIN="$node_bin" run_as_app_user \
      'cd / && exec env -i PATH="/usr/bin:/bin" HOME=/tmp NODE_OPTIONS= NODE_PATH= ADMIN_PASS="$ADMIN_PASS" APP_PATH="$APP_PATH" "$NODE_BIN" -e "require(process.env.APP_PATH + \"/node_modules/bcrypt\").hash(process.env.ADMIN_PASS, 12).then(function (h) { process.stdout.write(h); })"'
  )"
  if [[ ! "$hash" =~ ^\$2[aby]\$[0-9]{2}\$[./A-Za-z0-9]{53}$ ]]; then
    log "Error: password hash was refused."
    exit 1
  fi
  printf '%s' "$hash"
}

valid_admin_username() {
  local username="$1"
  [[ "$username" =~ ^[a-zA-Z0-9_-]{3,50}$ ]]
}

prompt_new_admin_account() {
  local current username password confirm hash
  current="$(read_admin_user || true)"
  if [[ -n "$current" ]]; then
    log "Current admin user: ${current}"
  else
    log "No admin user is saved."
  fi
  read -r -p "New username [${current:-admin}]: " username
  username="${username:-${current:-admin}}"
  if ! valid_admin_username "$username"; then
    log "Username must be 3-50 letters, numbers, underscores, or hyphens."
    return 1
  fi
  while true; do
    read -r -s -p "New password: " password
    printf '\n'
    if [[ "${#password}" -lt 12 ]]; then
      log "Password must be at least 12 characters."
      continue
    fi
    read -r -s -p "Confirm password: " confirm
    printf '\n'
    if [[ "$password" == "$confirm" ]]; then
      break
    fi
    log "Passwords do not match."
  done
  log "Saving admin account..."
  hash="$(hash_admin_password "$password")"
  write_admin_account "$username" "$hash"
  clear_admin_sessions
  log "Admin user is now ${username}."
  log "UniFi settings, rooms, and guest visits were left in place."
}

clear_admin_account() {
  write_admin_account "admin" "<bcrypt_hash_placeholder>"
  clear_admin_sessions
  log "Admin account cleared."
  log "Open /admin.html and use the first-run form. UniFi settings, rooms, and guest visits were left in place."
}

restart_service() {
  if [[ "$DRY_RUN" == "true" ]]; then
    log "[dry-run] Restarting ${SERVICE_NAME} service..."
    return 0
  fi
  log "Restarting ${SERVICE_NAME} service..."
  systemctl restart "${SERVICE_NAME}"
  if systemctl is-active --quiet "${SERVICE_NAME}"; then
    log "Service status: active"
    return 0
  fi
  log "Warning: ${SERVICE_NAME} is not active. Check: systemctl status ${SERVICE_NAME}"
  return 1
}

run_update() {
  reset_action_flags
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dry-run) DRY_RUN=true; shift ;;
      --no-restart) NO_RESTART=true; shift ;;
      --trusted-proxy)
        if [[ -z "${2:-}" ]]; then
          log "Error: --trusted-proxy needs an IP or CIDR."
          update_usage
          return 1
        fi
        TRUSTED_PROXY_ARG="$2"
        shift 2
        ;;
      -y|--yes) ASSUME_YES=true; shift ;;
      -h|--help) update_usage; return 0 ;;
      *)
        log "Unknown option: $1"
        update_usage
        return 1
        ;;
    esac
  done

  require_root
  require_app

  local skip_code_update=0
  if gp_is_root && ! gp_checkout_matches_recorded_source "${APP_PATH}"; then
    skip_code_update=1
  fi

  if [[ "$ASSUME_YES" != "true" && "$DRY_RUN" != "true" && "$skip_code_update" -eq 0 ]]; then
    log "This will update Guest Portal in ${APP_PATH}, run npm install, fix ownership,"
    if [[ "$NO_RESTART" == "true" ]]; then
      log "and leave the ${SERVICE_NAME} service running without a restart."
    else
      log "and restart the ${SERVICE_NAME} service."
    fi
    if ! confirm_action "Proceed?"; then
      log "Update cancelled."
      return 0
    fi
  fi

  log ""
  if [[ "$DRY_RUN" == "true" ]]; then
    log "Guest Portal update plan"
  else
    log "Updating Guest Portal"
  fi
  log "Application path: ${APP_PATH}"
  log ""

  if [[ "$skip_code_update" -ne 0 ]]; then
    log "Update refused: the code was not changed."
  fi
  if [[ "$skip_code_update" -eq 0 ]]; then
  run_step "Fixing ownership..." gp_chown_app_tree
  ensure_git_safe_directory "${APP_PATH}"
  if ! run_step "Deploying the verified tree..." gp_deploy_verified_tree; then
    log "Error: verified deploy failed in ${APP_PATH}."
    exit 1
  fi
  run_step "Installing npm dependencies..." run_as_app_user "cd '${APP_PATH}' && npm install"
  restore_generated_lockfile
  run_step "Ensuring upload directories exist..." bash -c "mkdir -p '${APP_PATH}/uploads/backgrounds'"
  run_step "Ensuring service user exists..." bash -c "
    groupadd --system '${APP_GROUP}' 2>/dev/null || true
    id -u '${APP_USER}' >/dev/null 2>&1 || useradd --system --gid '${APP_GROUP}' --home-dir '${APP_DIR}' --shell /usr/sbin/nologin '${APP_USER}'
  "
  run_step "Finalizing ownership..." gp_chown_app_tree

  if [[ -f "${APP_PATH}/scripts/updateguest.sh" ]]; then
    # A failed refresh must not skip the restart below.
    if ! run_step "Refreshing admin command and login message..." gp_install_admin_surfaces; then
      log "Warning: admin command refresh failed. The service restart will still run."
    fi
  fi
  fi

  if [[ "$skip_code_update" -eq 0 ]]; then
    if ! gp_configure_trusted_proxy; then
      log "Error: trustedProxy was not saved."
      return 1
    fi
  fi

  if [[ "$NO_RESTART" != "true" ]]; then
    run_step "Restarting ${SERVICE_NAME} service..." systemctl restart "${SERVICE_NAME}"
  fi

  if [[ "$DRY_RUN" == "true" ]]; then
    log ""
    if [[ "$skip_code_update" -ne 0 ]]; then
      log "Dry run: this update would be refused."
      return 1
    fi
    log "Dry run complete. No changes were made."
    return 0
  fi

  gp_refresh_update_cache || true

  log ""
  if [[ "$skip_code_update" -ne 0 ]]; then
    log "Update refused. Fix the recorded source, then run updateguest update again."
    if systemctl is-active --quiet "${SERVICE_NAME}"; then
      log "Service status: active"
    else
      log "Warning: ${SERVICE_NAME} is not active. Check: systemctl status ${SERVICE_NAME}"
    fi
    return 1
  fi
  log "Update complete."
  gp_warn_legacy_listen_host
  if systemctl is-active --quiet "${SERVICE_NAME}"; then
    log "Service status: active"
    return 0
  fi
  log "Warning: ${SERVICE_NAME} is not active. Check: systemctl status ${SERVICE_NAME}"
  return 1
}

run_status() {
  require_root
  require_app
  local commit="unknown" service_state account user
  commit="$(run_as_app_user "cd '${APP_PATH}' && git rev-parse --short HEAD" || true)"
  if systemctl is-active --quiet "${SERVICE_NAME}"; then
    service_state="active"
  else
    service_state="inactive"
  fi
  account="$(admin_account_state)"
  user="$(read_admin_user || true)"
  gp_refresh_update_cache || true
  log "Application path: ${APP_PATH}"
  log "Commit: ${commit:-unknown}"
  log "Service: ${service_state}"
  log "Update available: $(gp_cached_update_state)"
  log "Admin account: ${account}"
  if [[ -n "$user" ]]; then
    log "Admin user: ${user}"
  fi
}

run_restart() {
  reset_action_flags
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -y|--yes) ASSUME_YES=true; shift ;;
      -h|--help) log "Usage: updateguest restart [-y]"; return 0 ;;
      *) log "Unknown option: $1"; return 1 ;;
    esac
  done
  require_root
  if ! confirm_action "Restart ${SERVICE_NAME}?"; then
    log "Restart cancelled."
    return 0
  fi
  restart_service
}

run_repair() {
  reset_action_flags
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -y|--yes) ASSUME_YES=true; shift ;;
      -h|--help) log "Usage: updateguest repair [-y]"; return 0 ;;
      *) log "Unknown option: $1"; return 1 ;;
    esac
  done
  require_root
  require_app
  if ! confirm_action "Fix ownership of ${APP_PATH} and ${CONFIG_DIR}, then restart ${SERVICE_NAME}?"; then
    log "Repair cancelled."
    return 0
  fi
  log "Fixing ownership..."
  gp_chown_app_tree
  restart_service
}

run_admin() {
  reset_action_flags
  local action="menu"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      clear) action="clear"; shift ;;
      -y|--yes) ASSUME_YES=true; shift ;;
      -h|--help) admin_usage; return 0 ;;
      *)
        log "Unknown option: $1"
        admin_usage
        return 1
        ;;
    esac
  done

  require_root
  require_app

  if [[ "$action" == "clear" ]]; then
    if ! confirm_action "Clear the admin account so /admin.html shows the first-run form?"; then
      log "Admin recovery cancelled."
      return 0
    fi
    clear_admin_account
    restart_service
    return 0
  fi

  require_terminal
  while true; do
    log ""
    log "Admin account recovery"
    log "Admin account: $(admin_account_state)"
    local current
    current="$(read_admin_user || true)"
    if [[ -n "$current" ]]; then
      log "Admin user: ${current}"
    fi
    log "A sign-in lockout is stored in /etc/guest-portal/login-failures.json and clears after 10 minutes."
    log "UniFi settings, rooms, and guest visits stay in place."
    log ""
    log "  1) Set a new username and password"
    log "  2) Clear the account for the first-run form"
    log "  3) Restart the service to clear a sign-in lockout"
    log "  4) Back"
    log ""
    local choice
    read -r -p "Select [1-4]: " choice
    case "$choice" in
      1)
        if prompt_new_admin_account; then
          restart_service
        fi
        ;;
      2)
        ASSUME_YES=false
        if confirm_action "Clear the admin account so /admin.html shows the first-run form?"; then
          clear_admin_account
          restart_service
        else
          log "Admin recovery cancelled."
        fi
        ;;
      3)
        restart_service
        ;;
      4)
        return 0
        ;;
      *)
        log "Choose 1, 2, 3, or 4."
        ;;
    esac
  done
}

run_set_source() {
  local url="${1:-}"
  local branch="${2:-}"
  if [[ -z "$url" || -z "$branch" || "$url" == "-h" || "$url" == "--help" ]]; then
    log "Usage: updateguest set-source <url> <branch>"
    log "Records the git URL and branch in /var/lib/guest-portal/source.conf (root-owned)."
    log "Root installs use only that file. The checkout origin must match it."
    log "https URLs only, single-quoted, host on the allowlist (default github.com)."
    log "Pass the bare branch (main). origin/main is stored as main only when a remote named origin exists."
    return 0
  fi
  require_root
  local repo=""
  repo="$(resolve_app_dir || true)"
  if ! branch="$(gp_normalize_source_branch "$branch" "$repo")"; then
    return 1
  fi
  if [[ -z "$branch" ]]; then
    warn "Refusing source branch."
    return 1
  fi
  if [[ "$url" == -* || "$branch" == -* ]]; then
    warn "Refusing source: the URL and branch cannot start with '-'."
    return 1
  fi
  gp_write_source_conf "$url" "$branch" || return 1
  rm -f "$(gp_legacy_source_conf)"
  log "Recorded source branch ${branch}."
}

run_uninstall() {
  reset_action_flags
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -y|--yes) ASSUME_YES=true; shift ;;
      -h|--help)
        log "Usage: updateguest uninstall [-y]"
        log "Removes the admin command and the login message."
        log "Application files, /etc/guest-portal, and guest uploads stay in place."
        return 0
        ;;
      *)
        log "Unknown option: $1"
        return 1
        ;;
    esac
  done
  require_root
  if ! confirm_action "Remove the updateguest command and the login message?"; then
    log "Uninstall cancelled."
    return 0
  fi
  gp_remove_admin_surfaces
  log "Removed the Guest Portal admin command and login message."
  log "Application files, /etc/guest-portal, and guest uploads were left in place."
}

run_menu() {
  require_terminal
  while true; do
    log ""
    log "Guest Portal"
    log "Application path: ${APP_PATH}"
    log ""
    log "  1) Update application"
    log "  2) Preview update"
    log "  3) Admin account recovery"
    log "  4) Fix ownership and restart"
    log "  5) Restart service"
    log "  6) Show status"
    log "  7) Exit"
    log ""
    local choice
    read -r -p "Select [1-7]: " choice
    case "$choice" in
      1) run_update || true ;;
      2) run_update --dry-run || true ;;
      3) run_admin || true ;;
      4) ASSUME_YES=true run_repair -y || true ;;
      5) ASSUME_YES=true run_restart -y || true ;;
      6) run_status || true ;;
      7) log "Done."; return 0 ;;
      *) log "Choose 1 through 7." ;;
    esac
  done
}

dispatch() {
  if [[ $# -eq 0 ]]; then
    require_root
    require_app
    run_menu
    return 0
  fi

  local command="$1"
  case "$command" in
    -h|--help|help)
      usage
      ;;
    update)
      shift
      run_update "$@"
      ;;
    admin)
      shift
      run_admin "$@"
      ;;
    repair)
      shift
      run_repair "$@"
      ;;
    restart)
      shift
      run_restart "$@"
      ;;
    status)
      shift
      if [[ $# -gt 0 ]]; then
        log "status does not take options."
        return 1
      fi
      run_status
      ;;
    set-source)
      shift
      run_set_source "$@"
      ;;
    uninstall)
      shift
      run_uninstall "$@"
      ;;
    --version|version)
      gp_print_version
      ;;
    --dry-run|--no-restart|-y|--yes)
      run_update "$@"
      ;;
    *)
      log "Unknown command: ${command}"
      usage
      return 1
      ;;
  esac
}

gp_cli_main() {
  # Help and version work without root. Every other invocation re-execs
  # through sudo first, with the original arguments unchanged.
  if [[ "${1:-}" == "--install-admin" ]]; then
    local record_source=false
    if [[ "${2:-}" == "--record-source" ]]; then
      record_source=true
    fi
    gp_reexec_as_root "$@"
    require_root
    require_app
    if [[ "$record_source" == "true" ]]; then
      gp_record_source_first_setup "$APP_PATH" || true
    fi
    gp_install_admin_surfaces
    return 0
  fi
  case "${1:-}" in
    --version|version)
      gp_print_version
      return 0
      ;;
  esac
  if gp_args_request_help "$@"; then
    dispatch "$@"
    return 0
  fi
  gp_reexec_as_root "$@"
  dispatch "$@"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  gp_cli_main "$@"
fi
