#!/usr/bin/env bash
# Guest Portal LXC Setup Script
# https://github.com/bon1wheel636/guest-portal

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
HOSTNAME_ICON="${TAB}🏠${TAB}"
DISKSIZE="${TAB}💾${TAB}"
CPUCORE="${TAB}🧠${TAB}"
RAMSIZE="${TAB}🛠️${TAB}"
BRIDGE_ICON="${TAB}🌉${TAB}"
NETWORK="${TAB}📡${TAB}"
GATEWAY="${TAB}🌐${TAB}"
CREATING="${TAB}🚀${TAB}"
# Icon prefix kept with the other status labels. Current prompts do not print it.
# shellcheck disable=SC2034
STORAGE="${TAB}📸${TAB}"
PROXY="${TAB}🔒${TAB}"

msg_info() { echo -ne "${TAB}⏳${TAB}${YW}${1}...${CL}"; }
msg_ok() { echo -e "\r${CM}${GN}${1}${CL}"; }
msg_error() { echo -e "\r${CROSS}${RD}${1}${CL}" >&2; }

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

usage() {
  echo "Usage: bash install.sh [--branch <name>] [--dry-run] [--update [ctid]]"
  echo "       bash setup.sh [--dry-run] [--update [ctid]]"
  echo ""
  echo "  On Proxmox, prefer install.sh so git is not required on the host:"
  echo "    Download the tagged install.sh, verify its SHA-256, then run: bash install.sh"
  echo ""
  echo "  --dry-run       Show the selected plan and stop before making changes"
  echo "  --update [ctid] Update an existing Guest Portal LXC instead of creating a new one"
  echo "  --help          Show this help"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=true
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
  echo -e "${BL}"
  echo '   ____                 _     ____            _        _ '
  echo '  / ___|_   _  ___  ___| |_  |  _ \ ___  _ __| |_ __ _| |'
  echo ' | |  _| | | |/ _ \/ __| __| | |_) / _ \|  __| __/ _` | |'
  echo ' | |_| | |_| |  __/\__ \ |_  |  __/ (_) | |  | || (_| | |'
  echo '  \____|\__,_|\___||___/\__| |_|   \___/|_|   \__\__,_|_|'
  echo -e "${CL}"
  echo -e "${TAB}${DGN}Proxmox LXC Installer${CL}"
  echo ""
}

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
  local source="${BASH_SOURCE[0]}"
  if [[ -n "$source" && -f "$source" ]]; then
    cd "$(dirname "$source")" && pwd
    return 0
  fi
  return 1
}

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
  read -r -p "${prompt} [y/n] (default: ${default}): " answer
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

  read -r -p "  Existing container ID to update: " UPDATE_CT_ID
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
  echo -e "${CONTAINERID}${BOLD}${DGN}Container ID: ${BGN}${target_ct}${CL}"
  echo -e "${INFO}${YW}The updater prompts before code, service, app state, NAS path, or restart changes.${CL}"
  echo ""

  if [[ "$DRY_RUN" == "true" ]]; then
    echo -e "${TAB}${BOLD}Dry run only. Planned checks:${CL}"
    echo -e "${TAB}  - Detect app path (${var_app_dir} or legacy /root/guest-portal)"
    echo -e "${TAB}  - Update git checkout and npm dependencies if approved"
    echo -e "${TAB}  - Ensure ${var_app_user} service user and ownership if approved"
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
    read -r -p "  Existing mounted upload path (default: /mnt/nas/guest-photos): " update_mount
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
read -r -p "  Select [1/2] (default: 1): " SETTINGS_CHOICE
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
  read -r -p "  Container ID (default: ${NEXT_ID}): " input
  CT_ID=${input:-$NEXT_ID}

  # Validate CT ID is not in use
  while pct status "$CT_ID" &>/dev/null; do
    echo -e "${TAB}${RD}CT ID ${CT_ID} is already in use.${CL}"
    read -r -p "  Container ID: " CT_ID
  done

  # Hostname
  read -r -p "  Hostname (default: ${var_hostname}): " input
  CT_HOSTNAME=${input:-$var_hostname}

  # Disk Size
  read -r -p "  Disk Size in GB (default: ${var_disk}): " input
  CT_DISK=${input:-$var_disk}

  # CPU Cores
  read -r -p "  CPU Cores (default: ${var_cpu}): " input
  CT_CPU=${input:-$var_cpu}

  # RAM
  read -r -p "  RAM in MiB (default: ${var_ram}): " input
  CT_RAM=${input:-$var_ram}

  # Network Bridge
  echo ""
  echo -e "${TAB}Available bridges:"
  brctl show 2>/dev/null | awk 'NR>1 && $1 != "" {print "    " $1}' || echo "    vmbr0"
  echo ""
  read -r -p "  Network Bridge (default: ${var_bridge}): " input
  CT_BRIDGE=${input:-$var_bridge}

  # Network: DHCP vs Static
  echo ""
  echo -e "${TAB}IPv4 Configuration:"
  echo -e "${TAB}  1)  DHCP"
  echo -e "${TAB}  2)  Static IP"
  echo ""
  read -r -p "  Select [1/2] (default: 1): " net_choice
  net_choice=${net_choice:-1}

  if [[ "$net_choice" == "2" ]]; then
    read -r -p "  Static IP (CIDR, e.g. 192.168.1.100/24): " CT_STATIC_IP
    read -r -p "  Gateway (e.g. 192.168.1.1): " CT_GATEWAY
    read -r -p "  DNS Server (default: 1.1.1.1): " CT_DNS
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
  read -r -p "  Select [1/2] (default: 1): " privilege_choice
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
echo -e "${CONTAINERID}${BOLD}${DGN}Container ID: ${BGN}${CT_ID}${CL}"
echo -e "${HOSTNAME_ICON}${BOLD}${DGN}Hostname: ${BGN}${CT_HOSTNAME}${CL}"
echo -e "${DISKSIZE}${BOLD}${DGN}Disk Size: ${BGN}${CT_DISK} GB${CL}"
echo -e "${CPUCORE}${BOLD}${DGN}CPU Cores: ${BGN}${CT_CPU}${CL}"
echo -e "${RAMSIZE}${BOLD}${DGN}RAM Size: ${BGN}${CT_RAM} MiB${CL}"
echo -e "${BRIDGE_ICON}${BOLD}${DGN}Bridge: ${BGN}${CT_BRIDGE}${CL}"
echo -e "${NETWORK}${BOLD}${DGN}IPv4: ${BGN}${CT_IP_DISPLAY}${CL}"
echo -e "${TAB}${BOLD}${DGN}Isolation: ${BGN}${CT_PRIVILEGE_DISPLAY}${CL}"
echo ""
read -r -p "  Continue with these settings? [y/n] (default: y): " confirm
confirm=${confirm:-y}
if [[ "${confirm,,}" != "y" ]]; then
  echo "Setup cancelled."
  exit 0
fi

if [[ "$DRY_RUN" == "true" ]]; then
  echo ""
  echo -e "${TAB}${BOLD}Dry run complete. No containers, files, services, or mounts were changed.${CL}"
  echo -e "${TAB}  Planned app path: ${var_app_dir}"
  echo -e "${TAB}  Planned service user: ${var_app_user}"
  echo -e "${TAB}  Planned isolation: ${CT_PRIVILEGE_DISPLAY}"
  exit 0
fi

detect_os_template
detect_rootfs_storage
validate_bridge "$CT_BRIDGE"
ensure_ct_id_available "$CT_ID"

# ─── Create Container ──────────────────────────────────────────────────────

header_info
echo -e "${INFO}${YW}Using template: ${var_os_template}${CL}"
echo -e "${INFO}${YW}Using storage: ${var_rootfs_storage}:${CT_DISK}${CL}"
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

read -r -p "  Number of guest rooms to configure now (default: 2): " ROOM_COUNT
ROOM_COUNT=${ROOM_COUNT:-2}

declare -a ROOMS
for (( i=1; i<=ROOM_COUNT; i++ )); do
  echo ""
  read -r -p "  Room ${i} name: " ROOM_NAME
  read -r -p "  Room ${i} dashboard URL: " ROOM_URL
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
read -r -p "  Select [1/2] (default: 1): " admin_choice
admin_choice=${admin_choice:-1}

ADMIN_USER=""
ADMIN_HASH=""

if [[ "$admin_choice" == "1" ]]; then
  read -r -p "  Admin username (default: admin): " ADMIN_USER
  ADMIN_USER=${ADMIN_USER:-admin}
  ADMIN_USER="${ADMIN_USER// /}"

  if ! [[ "$ADMIN_USER" =~ ^[a-zA-Z0-9_-]{3,50}$ ]]; then
    msg_error "Username must be 3-50 characters: letters, numbers, underscore, hyphen only."
    exit 1
  fi

  while true; do
    read -r -sp "  Admin password: " ADMIN_PASS
    echo
    if [[ ${#ADMIN_PASS} -lt 12 ]]; then
      echo -e "${TAB}${RD}Password must be at least 12 characters. Try again.${CL}"
      continue
    fi
    read -r -sp "  Confirm password: " ADMIN_PASS_CONFIRM
    echo
    if [[ "$ADMIN_PASS" == "$ADMIN_PASS_CONFIRM" ]]; then
      break
    fi
    echo -e "${TAB}${RD}Passwords do not match. Try again.${CL}"
  done

  msg_info "Hashing admin password"
  ADMIN_PASS_B64=$(printf '%s' "$ADMIN_PASS" | base64 -w0)
  ADMIN_HASH=$(pct exec "$CT_ID" -- bash -c "
    export PASS_B64=$ADMIN_PASS_B64
    node -e 'require(\"bcrypt\").hash(Buffer.from(process.env.PASS_B64,\"base64\").toString(),12).then(console.log)'
  ")
  msg_ok "Admin credentials configured (${ADMIN_USER})"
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
  echo -e "${TAB}  Recommended: mount the NAS share on the Proxmox host, bind-mount it into this LXC,"
  echo -e "${TAB}  then rerun setup or configure option 3 with that in-container path."
  read -r -p "  Continue with container-managed mounting anyway? [y/n] (default: n): " mount_confirm
  mount_confirm=${mount_confirm:-n}
  if [[ "${mount_confirm,,}" != "y" ]]; then
    storage_choice=4
  fi
fi

case "$storage_choice" in
  1)
    echo ""
    read -r -p "  NFS server (e.g. 192.0.2.50): " nas_ip
    read -r -p "  NFS export path (e.g. /volume1/guest-photos): " nas_export
    read -r -p "  Mount point (default: /mnt/nas/guest-photos): " nas_mount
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
    read -r -p "  SMB server (e.g. 192.0.2.50): " nas_ip
    read -r -p "  SMB share name (e.g. guest-photos): " smb_share
    read -r -p "  SMB username: " smb_user
    read -r -sp "  SMB password: " smb_pass
    echo
    read -r -p "  Mount point (default: /mnt/nas/guest-photos): " nas_mount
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
    SMB_USER_B64=$(printf '%s' "$smb_user" | base64 -w0)
    SMB_PASS_B64=$(printf '%s' "$smb_pass" | base64 -w0)
    NAS_IP_B64=$(printf '%s' "$nas_ip" | base64 -w0)
    SMB_SHARE_B64=$(printf '%s' "$smb_share" | base64 -w0)
    NAS_MOUNT_B64=$(printf '%s' "$nas_mount" | base64 -w0)

    pct exec "$CT_ID" -- bash -c "
      apt-get install -y cifs-utils >/dev/null 2>&1 &&
      export SMB_U_B64=$SMB_USER_B64 SMB_P_B64=$SMB_PASS_B64 NAS_IP_B64=$NAS_IP_B64 SMB_SHARE_B64=$SMB_SHARE_B64 NAS_MOUNT_B64=$NAS_MOUNT_B64
      nas_ip=\$(printf '%s' \"\$NAS_IP_B64\" | base64 -d)
      smb_share=\$(printf '%s' \"\$SMB_SHARE_B64\" | base64 -d)
      nas_mount=\$(printf '%s' \"\$NAS_MOUNT_B64\" | base64 -d)
      mkdir -p \"\$nas_mount\" &&
      node -e '
        var fs = require(\"fs\");
        var u = Buffer.from(process.env.SMB_U_B64, \"base64\").toString();
        var p = Buffer.from(process.env.SMB_P_B64, \"base64\").toString();
        fs.writeFileSync(\"/etc/guest-portal/.smbcredentials\", \"username=\" + u + \"\\npassword=\" + p + \"\\n\", { mode: 0o600 });
      ' &&
      mount -t cifs \"//\${nas_ip}/\${smb_share}\" \"\$nas_mount\" -o credentials=/etc/guest-portal/.smbcredentials,uid=${APP_UID},gid=${APP_GID},file_mode=0660,dir_mode=0770,nosuid,nodev,noexec &&
      mkdir -p \"\$nas_mount/backgrounds\" &&
      echo \"//\${nas_ip}/\${smb_share} \${nas_mount} cifs credentials=/etc/guest-portal/.smbcredentials,uid=${APP_UID},gid=${APP_GID},file_mode=0660,dir_mode=0770,nosuid,nodev,noexec,_netdev 0 0\" >> /etc/fstab
    "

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
    read -r -p "  Existing mounted upload path (default: /mnt/nas/guest-photos): " nas_mount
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
  while true; do
    if [[ -z "${answer// }" ]]; then
      read -r -p "  Reverse proxy IP or CIDR (example 192.0.2.8, blank or skip to leave loopback): " answer || answer=""
    fi
    if [[ -z "${answer// }" || "${answer,,}" == "skip" ]]; then
      gp_warn_setup_proxy_skip
      return 2
    fi
    if normalized=$(gp_validate_setup_proxy "$answer"); then
      printf '%s' "$normalized"
      return 0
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
  read -r -p "  Enter the container IP address: " NODEJS_IP
fi

header_info
echo -e "${TAB}${BOLD}Reverse Proxy / HTTPS${CL}"
echo ""
echo -e "${GATEWAY}${DGN}Guest Portal backend: ${BGN}http://${NODEJS_IP}:3000${CL}"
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
read -r -p "  Select [1/2/3] (default: 1): " proxy_choice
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
    echo -e "${TAB}    Forward Hostname:   ${GN}${NODEJS_IP}${CL}"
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
    read -r -p "  NGINX hostname (default: guest-portal-nginx): " nginx_hostname
    nginx_hostname=${nginx_hostname:-"guest-portal-nginx"}

    NEXT_NGINX_ID=$((CT_ID + 1))
    read -r -p "  NGINX container ID (default: ${NEXT_NGINX_ID}): " nginx_id
    nginx_id=${nginx_id:-$NEXT_NGINX_ID}

    read -r -p "  Network bridge (default: ${CT_BRIDGE}): " nginx_bridge
    nginx_bridge=${nginx_bridge:-$CT_BRIDGE}

    echo ""
    echo -e "${TAB}  NGINX IPv4 Configuration:"
    echo -e "${TAB}    1)  DHCP"
    echo -e "${TAB}    2)  Static IP"
    echo ""
    read -r -p "  Select [1/2] (default: 2): " nginx_net_choice
    nginx_net_choice=${nginx_net_choice:-2}

    if [[ "$nginx_net_choice" == "2" ]]; then
      read -r -p "  Static IP (CIDR, e.g. 192.168.1.101/24): " nginx_ip
      read -r -p "  Gateway (e.g. 192.168.1.1): " nginx_gw
      read -r -p "  DNS Server (default: 1.1.1.1): " nginx_dns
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
    echo -e "${TAB}  pct exec ${nginx_id} -- bash -c 'apt install -y certbot python3-certbot-nginx'"
    echo -e "${TAB}  pct exec ${nginx_id} -- certbot --nginx -d guestportal.yourdomain.com"
    echo ""
    ;;
  3)
    echo ""
    echo -e "${CM}${GN}Skipping reverse proxy setup${CL}"
    echo ""
    echo -e "${INFO}${YW}Node listens on 127.0.0.1:3000 by default. If the proxy is on another host, set listenHost in /etc/guest-portal/config.json to ${NODEJS_IP} and trustedProxy to the proxy address, then restart guest-portal.${CL}"
    echo -e "${TAB}  See PROXY.md and the example nginx config in the repo at:"
    echo -e "${TAB}  ${var_app_dir}/nginx/guestportal.conf"
    echo ""
    ;;
  *)
    echo -e "${CM}${GN}Skipping reverse proxy setup${CL}"
    ;;
esac

# ─── Setup Complete ────────────────────────────────────────────────────────

header_info
echo -e "${CREATING}${GN}${BOLD}Guest Portal setup has been completed successfully!${CL}"
echo ""
echo -e "${CONTAINERID}${BOLD}${DGN}Container ID: ${BGN}${CT_ID}${CL}  (${CT_HOSTNAME})"
echo -e "${GATEWAY}${BOLD}${DGN}Backend: ${BGN}http://${NODEJS_IP}:3000${CL}"
echo -e "${PROXY}${BOLD}${DGN}Admin Panel: ${BGN}http://${NODEJS_IP}:3000/admin.html${CL}"
echo ""
echo -e "${TAB}${BOLD}Key Paths (inside container):${CL}"
echo -e "${TAB}  Application:   ${var_app_dir}/"
echo -e "${TAB}  Config:        /etc/guest-portal/config.json"
echo -e "${TAB}  Data:          /etc/guest-portal/storage.json"
echo -e "${TAB}  Service:       systemctl status guest-portal"
echo ""
echo -e "${TAB}${BOLD}Useful Commands:${CL}"
echo -e "${TAB}  ${DGN}pct enter ${CT_ID}${CL}                    Enter the container"
echo -e "${TAB}  ${DGN}pct exec ${CT_ID} -- systemctl status guest-portal${CL}"
echo -e "${TAB}  ${DGN}pct exec ${CT_ID} -- journalctl -u guest-portal -f${CL}"
echo -e "${TAB}  ${DGN}bash -c \"\$(curl -fsSL .../install.sh)\"${CL}  Install/update without git on host"
echo -e "${TAB}  ${DGN}pct exec ${CT_ID} -- updateguest${CL}         Update app from inside container"
echo -e "${TAB}  ${DGN}pct exec ${CT_ID} -- updateguest --dry-run${CL} Preview update steps"
echo ""
if [[ -z "$ADMIN_HASH" || "$ADMIN_HASH" == *"placeholder"* ]]; then
  echo -e "${INFO}${YW}Visit /admin.html to create your admin account on first login.${CL}"
else
  echo -e "${CM}${GN}Admin credentials are configured. Log in at /admin.html as ${BOLD}${ADMIN_USER}${CL}"
fi
echo ""
