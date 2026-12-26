#!/usr/bin/env bash
# Guest Portal in-container setup
# Run inside the Guest Portal LXC as root.
#
# Remote one-liner:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/main/scripts/setup-container.sh)"
#
# Local copy from a git checkout:
#   bash /opt/guest-portal/scripts/setup-container.sh

set -euo pipefail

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
GATEWAY="${TAB}🌐${TAB}"
CREATING="${TAB}🚀${TAB}"

msg_info() { echo -ne "${TAB}⏳${TAB}${YW}${1}...${CL}"; }
msg_ok() { echo -e "\r${CM}${GN}${1}${CL}"; }
msg_error() { echo -e "\r${CROSS}${RD}${1}${CL}" >&2; }

# Same NAS checks as setup.sh. Values are written to fstab and passed to shells.
nas_value_is_safe() {
  local value="$1"
  [[ -n "$value" ]] || return 1
  if [[ "$value" =~ [[:cntrl:]] ]]; then
    return 1
  fi
  if [[ "$value" == *[[:space:]]* || "$value" == *'#'* ]]; then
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

smb_password_is_safe() {
  local value="$1"
  if [[ "$value" =~ [[:cntrl:]] ]]; then
    return 1
  fi
  return 0
}

DRY_RUN=false
UPDATE_MODE=false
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
CT_UNPRIVILEGED=1

usage() {
  cat <<'EOF'
Usage: setup-container.sh [--dry-run] [--update] [--help]

Install or update Guest Portal inside the current LXC/container.

Options:
  --dry-run   Show the planned steps without making changes
  --update    Refresh code, dependencies, systemd unit, and updateguest
  --help      Show this help
EOF
}

header_info() {
  clear
  echo -e "${BL}"
  echo '   ____                 _     ____            _        _ '
  echo '  / ___|_   _  ___  ___| |_  |  _ \ ___  _ __| |_ __ _| |'
  echo ' | |  _| | | |/ _ \/ __| __| | |_) / _ \|  __| __/ _` | |'
  echo ' | |_| | |_| |  __/\__ \ |_  |  __/ (_) | |  | || (_| | |'
  echo '  \____|\__,_|\___||___/\__| |_|   \___/|_|   \__\__,_|_|'
  echo -e "${CL}"
  echo -e "${TAB}${DGN}Guest Portal Container Setup${CL}"
  echo ""
}

prompt_yes_no() {
  local prompt="$1"
  local default="${2:-n}"
  local answer
  read -r -p "${prompt} [y/n] (default: ${default}): " answer
  answer=${answer:-$default}
  [[ "${answer,,}" == "y" ]]
}

# A root-owned command that the service user cannot rewrite.
gp_installed_command_trusted() {
  local path="/usr/local/bin/updateguest"
  local owner mode
  [[ -f "$path" && ! -L "$path" ]] || return 1
  owner="$(stat -c '%u' "$path" 2>/dev/null || echo 1)"
  mode="$(stat -c '%a' "$path" 2>/dev/null || echo 666)"
  [[ "$owner" == "0" && $((8#$mode & 022)) -eq 0 ]]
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

# Download one MANIFEST-listed file into a new directory under the root-owned
# state dir. Refuse a path that already exists. Never use a fixed name in /tmp.
# The caller passes a repo-relative path such as scripts/updateguest.sh.
gp_root_download() {
  local relpath="$1"
  local name stage dest manifest
  name="$(basename "$relpath")"
  if [[ "$relpath" == *..* || "$name" == -* || "$name" != *.* ]]; then
    msg_error "Refusing download: ${relpath}"
    return 1
  fi
  if [[ -L /var/lib/guest-portal ]]; then
    msg_error "Refusing download: /var/lib/guest-portal is a symlink"
    return 1
  fi
  install -d -o root -g root -m 0700 /var/lib/guest-portal
  stage="$(mktemp -d /var/lib/guest-portal/bootstrap.XXXXXX)"
  dest="${stage}/${name}"
  manifest="${stage}/MANIFEST.md"
  if [[ -e "$dest" || -L "$dest" ]]; then
    msg_error "Refusing download: ${dest} already exists"
    rm -rf "$stage"
    return 1
  fi
  if ! curl -fsSL "${var_repo_raw}/${relpath}" -o "$dest"; then
    msg_error "Download failed: ${var_repo_raw}/${relpath}"
    rm -rf "$stage"
    return 1
  fi
  if ! curl -fsSL "${var_repo_raw}/MANIFEST.md" -o "$manifest"; then
    msg_error "Download failed: ${var_repo_raw}/MANIFEST.md"
    rm -rf "$stage"
    return 1
  fi
  if ! gp_manifest_blob_ok "$dest" "$relpath" "$manifest"; then
    msg_error "Refusing ${relpath}: SHA-256 does not match MANIFEST.md at ${var_bootstrap_ref}"
    rm -rf "$stage"
    return 1
  fi
  chmod 755 "$dest"
  printf '%s' "$dest"
}

install_updateguest_command() {
  local first="${1:-}"
  local flag="" staged
  if [[ "$first" == "first" ]]; then
    flag="--record-source"
  fi
  if gp_installed_command_trusted; then
    /usr/local/bin/updateguest --install-admin $flag
    return 0
  fi
  staged="$(gp_root_download "scripts/updateguest.sh")" || return 1
  install -o root -g root -m 755 "$staged" /usr/local/bin/updateguest
  /usr/local/bin/updateguest --install-admin $flag
}

run_as_app_user() {
  su -s /bin/bash -c "$1" "${var_app_user}"
}

ensure_git_safe_directory() {
  local app_path="$1"
  run_as_app_user "git config --global --add safe.directory '${app_path}'" 2>/dev/null || true
}

bootstrap_required_scripts() {
  local script staged dest
  mkdir -p "${var_app_dir}/scripts"
  for script in setup-prompts.sh updateguest.sh; do
    dest="${var_app_dir}/scripts/${script}"
    if [[ -L "$dest" ]]; then
      msg_error "Refusing to download ${script}: ${dest} is a symlink"
      return 1
    fi
    if [[ ! -f "$dest" ]]; then
      msg_info "Downloading ${script}"
      staged="$(gp_root_download "scripts/${script}")" || return 1
      cp -P "$staged" "$dest"
      msg_ok "Downloaded ${script}"
    fi
  done
  chmod 755 "${var_app_dir}/scripts/"*.sh 2>/dev/null || true
  chown -R "${var_app_user}:${var_app_group}" "${var_app_dir}/scripts"
}

refresh_updateguest_command() {
  local first_setup="${1:-}"
  install_updateguest_command "$first_setup"
}

discard_installer_script_changes() {
  local path
  # package-lock.json is included because npm install rewrites it in the
  # deployed checkout and the next fast-forward then refuses to merge.
  local checkout_paths=(scripts/updateguest.sh scripts/setup-prompts.sh scripts/setup-container.sh package-lock.json)
  if [[ ! -d "${var_app_dir}/.git" ]]; then
    return 0
  fi
  for path in "${checkout_paths[@]}"; do
    run_as_app_user "cd '${var_app_dir}' && if git ls-files --error-unmatch '${path}' >/dev/null 2>&1; then git checkout -- '${path}'; elif [[ -e '${path}' ]]; then rm -rf '${path}'; fi" || true
  done
}

refresh_repository_checkout() {
  if [[ ! -d "${var_app_dir}/.git" ]]; then
    msg_info "Cloning Guest Portal repository"
    git clone "${var_repo}" "${var_app_dir}" >/dev/null 2>&1
    msg_ok "Cloned repository into container"
  else
    msg_info "Updating existing repository checkout"
    chown -R "${var_app_user}:${var_app_group}" "${var_app_dir}"
    ensure_git_safe_directory "${var_app_dir}"
    discard_installer_script_changes
    if ! run_as_app_user "cd '${var_app_dir}' && git pull --ff-only"; then
      echo -e "${INFO}${YW}Local checkout changes blocked git pull. Restoring tracked files and retrying.${CL}"
      run_as_app_user "cd '${var_app_dir}' && git checkout -- ." || true
      # Keep settings.local. It is the untracked file of live install values.
      run_as_app_user "cd '${var_app_dir}' && git clean -fd -e uploads -e settings.local" || true
      discard_installer_script_changes
      if ! run_as_app_user "cd '${var_app_dir}' && git pull --ff-only"; then
        msg_error "Could not git pull in ${var_app_dir}; downloading required helper scripts instead."
        bootstrap_required_scripts
        refresh_updateguest_command
        return 0
      fi
    fi
    msg_ok "Repository updated"
  fi
  chown -R "${var_app_user}:${var_app_group}" "${var_app_dir}" /etc/guest-portal
}

install_node_dependencies() {
  msg_info "Installing Node.js dependencies"
  ensure_git_safe_directory "${var_app_dir}"
  run_as_app_user "cd '${var_app_dir}' && npm install"
  run_as_app_user "cd '${var_app_dir}' && git checkout -- package-lock.json" || true
  mkdir -p "${var_app_dir}/uploads/backgrounds"
  chown -R "${var_app_user}:${var_app_group}" "${var_app_dir}" /etc/guest-portal
  bootstrap_required_scripts
  refresh_updateguest_command first
  msg_ok "Installed Node.js dependencies"
}

load_setup_prompts() {
  gp_app_dir="$var_app_dir"
  gp_app_user="$var_app_user"
  gp_app_group="$var_app_group"
  gp_repo="$var_repo"
  local prompts_file
  prompts_file="$(gp_root_download "scripts/setup-prompts.sh")" || exit 1
  # Follow the helper so assignments above are visible to its checks.
  # shellcheck source=setup-prompts.sh
  source "$prompts_file"
}

run_standard_setup_wizard() {
  gp_prompt_room_configuration || return 1
  gp_prompt_admin_configuration || return 1

  msg_info "Writing configuration files"
  gp_write_setup_config_files
  msg_ok "Configuration files written"

  msg_info "Setting up systemd service"
  gp_install_systemd_service
  gp_restart_service
  msg_ok "Systemd service enabled and started"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=true; shift ;;
    --update) UPDATE_MODE=true; shift ;;
    --help|-h) usage; exit 0 ;;
    *)
      msg_error "Unknown argument: $1"
      usage
      exit 1
      ;;
  esac
done

header_info

if [[ "$(id -u)" -ne 0 ]]; then
  msg_error "Run this script as root inside the Guest Portal container."
  exit 1
fi

if [[ "$UPDATE_MODE" == "true" ]]; then
  echo -e "${TAB}${BOLD}Update Guest Portal (container)${CL}"
  echo ""
  if [[ "$DRY_RUN" == "true" ]]; then
    echo -e "${TAB}  - git pull --ff-only in ${var_app_dir}"
    echo -e "${TAB}  - npm install"
    echo -e "${TAB}  - refresh updateguest and systemd unit"
    echo -e "${TAB}  - restart guest-portal"
    exit 0
  fi

  refresh_updateguest_command
  if command -v updateguest >/dev/null 2>&1; then
    updateguest -y
  else
    msg_info "Updating application code"
    chown -R "${var_app_user}:${var_app_group}" "${var_app_dir}" /etc/guest-portal
    ensure_git_safe_directory "${var_app_dir}"
    run_as_app_user "cd '${var_app_dir}' && git checkout -- . && git pull --ff-only && npm install && { git checkout -- package-lock.json || true; }"
    mkdir -p "${var_app_dir}/uploads/backgrounds"
    chown -R "${var_app_user}:${var_app_group}" "${var_app_dir}" /etc/guest-portal
    install_updateguest_command
    msg_ok "Application code updated"
    systemctl restart guest-portal
  fi

  echo ""
  echo -e "${CM}${GN}Guest Portal container update complete.${CL}"
  exit 0
fi

if [[ "$DRY_RUN" == "true" ]]; then
  echo -e "${TAB}${BOLD}Dry run only. Planned container setup:${CL}"
  echo -e "${TAB}  - Install git, curl, nodejs, npm"
  echo -e "${TAB}  - Clone or refresh ${var_repo} in ${var_app_dir}"
  echo -e "${TAB}  - Detect existing install and offer recovery options if present"
  echo -e "${TAB}  - Configure rooms, admin account, and systemd service"
  echo -e "${TAB}  - Optional NAS upload path"
  exit 0
fi

msg_info "Updating OS and installing dependencies"
apt-get update >/dev/null 2>&1
apt-get install -y git curl nodejs npm >/dev/null 2>&1
msg_ok "Installed OS dependencies"

msg_info "Creating application service user"
groupadd --system "${var_app_group}" 2>/dev/null || true
id -u "${var_app_user}" >/dev/null 2>&1 || useradd --system --gid "${var_app_group}" --home-dir "${var_app_dir}" --shell /usr/sbin/nologin "${var_app_user}"
mkdir -p "${var_app_dir}" /etc/guest-portal
chown "${var_app_user}:${var_app_group}" "${var_app_dir}" /etc/guest-portal
msg_ok "Application service user ready"

refresh_repository_checkout
install_node_dependencies

load_setup_prompts

GP_SETUP_MODE="fresh"
GP_REBUILD_KEEP_UPLOADS=true
if gp_existing_install_detected; then
  gp_prompt_install_recovery_menu
fi

case "$GP_SETUP_MODE" in
  cancel)
    echo -e "${TAB}${YW}Setup cancelled.${CL}"
    exit 0
    ;;
  update_only)
    gp_handle_update_only_mode
    exit 0
    ;;
  repair)
    gp_handle_repair_mode
    exit 0
    ;;
  reset_admin)
    gp_handle_reset_admin_mode || exit 1
    exit 0
    ;;
  reset_rooms)
    gp_handle_reset_rooms_mode || exit 1
    exit 0
    ;;
  reset_guests)
    gp_handle_reset_guests_mode
    exit 0
    ;;
  rebuild)
    gp_confirm_rebuild_install || exit 0
    msg_info "Removing existing install state"
    gp_wipe_install_state "$GP_REBUILD_KEEP_UPLOADS"
    gp_reset_application_code true "$GP_REBUILD_KEEP_UPLOADS" || exit 1
    chown -R "${var_app_user}:${var_app_group}" "${var_app_dir}" /etc/guest-portal
    install_updateguest_command
    msg_ok "Existing install removed"
    GP_SETUP_MODE="fresh"
    load_setup_prompts
    run_standard_setup_wizard || exit 1
    ;;
  fresh|continue)
    run_standard_setup_wizard || exit 1
    ;;
  *)
    msg_error "Unknown setup mode: ${GP_SETUP_MODE}"
    exit 1
    ;;
esac

header_info
echo -e "${TAB}${BOLD}Photo Upload Storage${CL}"
echo ""
echo -e "${INFO}${YW}By default, photos are stored locally at ${var_app_dir}/uploads/${CL}"
echo -e "${TAB}  For unprivileged LXCs, prefer mounting NAS storage on the Proxmox host"
echo -e "${TAB}  and bind-mounting it into the container, then choose option 3."
echo ""
echo -e "${TAB}  1)  Mount an NFS share"
echo -e "${TAB}  2)  Mount an SMB/CIFS share"
echo -e "${TAB}  3)  Use an existing mounted directory"
echo -e "${TAB}  4)  Skip — use local storage (configure later in Admin panel)"
echo ""
read -r -p "  Select [1/2/3/4] (default: 4): " storage_choice
storage_choice=${storage_choice:-4}

if [[ "$CT_UNPRIVILEGED" == "1" && ( "$storage_choice" == "1" || "$storage_choice" == "2" ) ]]; then
  echo ""
  echo -e "${INFO}${YW}Container-managed NFS/SMB mounts often require privileged containers or extra Proxmox features.${CL}"
  read -r -p "  Continue with container-managed mounting anyway? [y/n] (default: n): " mount_confirm
  mount_confirm=${mount_confirm:-n}
  if [[ "${mount_confirm,,}" != "y" ]]; then
    storage_choice=4
  fi
fi

case "$storage_choice" in
  1)
    read -r -p "  NFS server (e.g. 192.0.2.50): " nas_ip
    read -r -p "  NFS export path (e.g. /volume1/guest-photos): " nas_export
    read -r -p "  Mount point (default: /mnt/nas/guest-photos): " nas_mount
    nas_mount=${nas_mount:-/mnt/nas/guest-photos}

    if ! require_safe_nas_value "NFS server" "$nas_ip" \
      || ! require_safe_nas_value "NFS export path" "$nas_export" \
      || ! require_safe_nas_value "Mount point" "$nas_mount"; then
      msg_error "NFS values were not written."
    else
    msg_info "Installing NFS client and mounting share"
    apt-get install -y nfs-common >/dev/null 2>&1
    mkdir -p "${nas_mount}"
    mount -t nfs -o nosuid,nodev,noexec "${nas_ip}:${nas_export}" "${nas_mount}"
    mkdir -p "${nas_mount}/backgrounds"
    chown -R "${var_app_user}:${var_app_group}" "${nas_mount}" 2>/dev/null || true
    printf '%s:%s %s nfs defaults,_netdev,nosuid,nodev,noexec 0 0\n' "$nas_ip" "$nas_export" "$nas_mount" >> /etc/fstab

    # shellcheck disable=SC2016
    if mountpoint -q "${nas_mount}" && su -s /bin/sh -c 'test -w "$1"' "${var_app_user}" unused "${nas_mount}"; then
      MOUNT_B64=$(printf '%s' "$nas_mount" | base64 -w0)
      export MOUNT_B64
      node -e 'var fs=require("fs");var c=JSON.parse(fs.readFileSync("/etc/guest-portal/config.json","utf8"));c.uploadDir=Buffer.from(process.env.MOUNT_B64,"base64").toString();fs.writeFileSync("/etc/guest-portal/config.json",JSON.stringify(c,null,2))'
      chown -R "${var_app_user}:${var_app_group}" /etc/guest-portal
      systemctl restart guest-portal
      msg_ok "NFS mount configured at ${nas_mount}"
    else
      msg_error "NFS mount failed or is not writable by ${var_app_user}."
    fi
    fi
    ;;
  2)
    read -r -p "  SMB server (e.g. 192.0.2.50): " nas_ip
    read -r -p "  SMB share name (e.g. guest-photos): " nas_share
    read -r -p "  SMB username: " nas_user
    read -r -sp "  SMB password: " nas_pass
    echo
    read -r -p "  Mount point (default: /mnt/nas/guest-photos): " nas_mount
    nas_mount=${nas_mount:-/mnt/nas/guest-photos}

    if ! require_safe_nas_value "SMB server" "$nas_ip" \
      || ! require_safe_nas_value "SMB share name" "$nas_share" \
      || ! require_safe_nas_value "SMB username" "$nas_user" \
      || ! require_safe_nas_value "Mount point" "$nas_mount"; then
      msg_error "SMB values were not written."
    elif ! smb_password_is_safe "$nas_pass"; then
      msg_error "SMB password contains a newline or other control character."
    else
    msg_info "Installing SMB client and mounting share"
    apt-get install -y cifs-utils >/dev/null 2>&1
    mkdir -p /etc/guest-portal
    umask 077
    install -m 600 /dev/null /etc/guest-portal/.smbcredentials
    SMB_USER_B64=$(printf '%s' "$nas_user" | base64 -w0)
    SMB_PASS_B64=$(printf '%s' "$nas_pass" | base64 -w0)
    SMB_USER_B64="$SMB_USER_B64" SMB_PASS_B64="$SMB_PASS_B64" node -e '
      var fs = require("fs");
      var u = Buffer.from(process.env.SMB_USER_B64, "base64").toString();
      var p = Buffer.from(process.env.SMB_PASS_B64, "base64").toString();
      fs.writeFileSync("/etc/guest-portal/.smbcredentials", "username=" + u + "\npassword=" + p + "\n", { mode: 0o600 });
    '
    mkdir -p "${nas_mount}"
    mount -t cifs "//${nas_ip}/${nas_share}" "${nas_mount}" -o credentials=/etc/guest-portal/.smbcredentials,uid="$(id -u "${var_app_user}")",gid="$(id -g "${var_app_user}")",file_mode=0660,dir_mode=0770,nosuid,nodev,noexec
    mkdir -p "${nas_mount}/backgrounds"
    printf '//%s/%s %s cifs credentials=/etc/guest-portal/.smbcredentials,uid=%s,gid=%s,file_mode=0660,dir_mode=0770,_netdev,nosuid,nodev,noexec 0 0\n' \
      "$nas_ip" "$nas_share" "$nas_mount" "$(id -u "${var_app_user}")" "$(id -g "${var_app_user}")" >> /etc/fstab

    # shellcheck disable=SC2016
    if mountpoint -q "${nas_mount}" && su -s /bin/sh -c 'test -w "$1"' "${var_app_user}" unused "${nas_mount}"; then
      MOUNT_B64=$(printf '%s' "$nas_mount" | base64 -w0)
      export MOUNT_B64
      node -e 'var fs=require("fs");var c=JSON.parse(fs.readFileSync("/etc/guest-portal/config.json","utf8"));c.uploadDir=Buffer.from(process.env.MOUNT_B64,"base64").toString();fs.writeFileSync("/etc/guest-portal/config.json",JSON.stringify(c,null,2))'
      chown -R "${var_app_user}:${var_app_group}" /etc/guest-portal
      systemctl restart guest-portal
      msg_ok "SMB mount configured at ${nas_mount}"
    else
      msg_error "SMB mount failed or is not writable by ${var_app_user}."
    fi
    fi
    ;;
  3)
    read -r -p "  Existing mounted upload path (default: /mnt/nas/guest-photos): " nas_mount
    nas_mount=${nas_mount:-/mnt/nas/guest-photos}
    # shellcheck disable=SC2016
    if ! require_safe_nas_value "Upload path" "$nas_mount"; then
      msg_error "Upload path was not written."
    elif [[ -d "${nas_mount}" ]] && su -s /bin/sh -c 'test -w "$1"' "${var_app_user}" unused "${nas_mount}"; then
      # shellcheck disable=SC2016
      su -s /bin/sh -c 'mkdir -p "$1/backgrounds"' "${var_app_user}" unused "${nas_mount}"
      MOUNT_B64=$(printf '%s' "$nas_mount" | base64 -w0)
      export MOUNT_B64
      node -e 'var fs=require("fs");var c=JSON.parse(fs.readFileSync("/etc/guest-portal/config.json","utf8"));c.uploadDir=Buffer.from(process.env.MOUNT_B64,"base64").toString();fs.writeFileSync("/etc/guest-portal/config.json",JSON.stringify(c,null,2))'
      chown -R "${var_app_user}:${var_app_group}" /etc/guest-portal
      systemctl restart guest-portal
      msg_ok "Upload path set to existing mount ${nas_mount}"
    else
      msg_error "Path does not exist or is not writable by ${var_app_user}."
    fi
    ;;
  *)
    echo -e "${CM}${GN}Using default local storage${CL}"
    ;;
esac

NODEJS_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
if [[ -z "$NODEJS_IP" ]]; then
  read -r -p "  Enter this container IP address: " NODEJS_IP
fi

header_info
echo -e "${CREATING}${GN}${BOLD}Guest Portal container setup complete.${CL}"
echo ""
echo -e "${GATEWAY}${BOLD}${DGN}Backend: ${BGN}http://${NODEJS_IP}:3000${CL}"
echo -e "${GATEWAY}${BOLD}${DGN}Admin Panel: ${BGN}http://${NODEJS_IP}:3000/admin.html${CL}"
gp_admin_login_message
echo ""
echo -e "${TAB}${BOLD}Next steps:${CL}"
echo -e "${TAB}  - Point Nginx Proxy Manager or another reverse proxy to http://${NODEJS_IP}:3000"
echo -e "${TAB}  - See PROXY.md in ${var_app_dir} for HTTPS guidance"
echo -e "${TAB}  - Run ${DGN}updateguest${CL} later for routine code updates"
echo ""
