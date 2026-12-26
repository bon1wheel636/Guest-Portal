# 🚀 Guest Portal Deployment Guide

This document provides complete instructions for installing and deploying the Guest Portal application in a secure and containerized Proxmox environment.

---

## 📦 Setup Instructions

Choose one of the install paths below. **Git is not required on the Proxmox host** for either path.

### Path A — Remote installer from Proxmox host (recommended)

Run this from a **clean root shell** on the Proxmox host. Do not export `BASH_ENV` or `ENV`. The preferred form downloads the file, then starts it with a clean environment:

```bash
curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/install.sh -o /root/guest-portal-install.sh && env -i bash /root/guest-portal-install.sh
```

`env -i bash` clears `HTTPS_PROXY`, `HTTP_PROXY`, `NO_PROXY`, and the lowercase forms before `install.sh` starts. On a proxy-only host, download `install.sh` from the `v1.5.0` tag and run it with those variables set:

```bash
curl -fsSLO https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/install.sh
HTTPS_PROXY=http://192.0.2.8:8080 HTTP_PROXY=http://192.0.2.8:8080 NO_PROXY=localhost,127.0.0.1 bash install.sh
```

The one-liner still works, but it inherits `BASH_ENV` from the current shell before `install.sh` can clear it. Prefer the download-then-`env -i bash` form above.

Download the tagged installer, check its SHA-256, then run it. `install.sh` downloads the pinned `Guest-Portal-v1.5.0.tar.gz` release asset, checks that tarball SHA-256, and only then extracts and runs `setup.sh`.

```bash
curl -fsSLO https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/install.sh
echo "<sha256>  install.sh" | sha256sum -c -
bash install.sh
```

Preview the plan without making changes:

```bash
curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/install.sh -o /root/guest-portal-install.sh && env -i bash /root/guest-portal-install.sh --dry-run
bash install.sh --dry-run
```

`env -i bash` clears the proxy variables. On a proxy-only host, run `bash install.sh --dry-run` with `HTTPS_PROXY`, `HTTP_PROXY`, and `NO_PROXY` set.

Update an existing container from the host:

```bash
curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/install.sh -o /root/guest-portal-install.sh && env -i bash /root/guest-portal-install.sh --update <ctid>
bash install.sh --update <ctid>
```

`env -i bash` clears the proxy variables. On a proxy-only host, run `bash install.sh --update <ctid>` with `HTTPS_PROXY`, `HTTP_PROXY`, and `NO_PROXY` set.

`install.sh` keeps `HTTPS_PROXY`, `HTTP_PROXY`, `NO_PROXY`, and the lowercase forms when each value uses only letters, digits, `.`, `-`, `_`, `:`, `/`, `@`, `%`, `,`, `[`, `]`, and `+`. A value that fails that check is dropped with a warning. `env -i bash` clears `HTTPS_PROXY`, `HTTP_PROXY`, `NO_PROXY`, and the lowercase forms, so a proxy-only host should download `install.sh` from the `v1.5.0` tag and run `bash install.sh` with the proxy variables set.

Upgrade notes, if a checkout fails after this installer is published:

- Reduced environment: rerun from a clean root shell, and set proxy variables again if the host needs them.
- Helper re-hash: restore `scripts/lib/readout.sh` so its SHA-256 matches `MANIFEST.md`.
- Group-writable helper path: run `chmod go-w` on `scripts`, `scripts/lib`, and `scripts/lib/readout.sh`.
- MANIFEST mismatch: restore the checkout files, or copy a matching `MANIFEST.md` from the same commit.

The same install commands, proxy note, and upgrade notes are in the [README Proxmox setup section](README.md#proxmox-production-no-git-on-host).

Host requirements: `curl`, `bash`, and Proxmox `pct`. Git stays inside the container. The bootstrap downloads the pinned release tarball and stops if the SHA-256 is missing or does not match. It then runs the extracted `setup.sh` with stdin closed. A lone `setup.sh` needs `scripts/lib/readout.sh` next to the script; it does not load one from the current directory. The installer prints the LXC build readout; `--plain` or `NO_COLOR` keeps that readout log-safe.

### Path B — Manual LXC, then setup inside the container

Use this if you prefer to create the LXC yourself (Proxmox UI, Terraform, another tool) and only run Guest Portal setup inside it.

**Container minimums**

| Setting | Recommended |
|---------|-------------|
| OS template | Debian 13 preferred (`debian-13-standard`); Debian 12 used if 13 is not downloaded |
| CPU | 1 core |
| RAM | 512 MiB |
| Disk | 4 GB |
| Network | DHCP or static on your guest VLAN bridge |
| Features | `nesting=1` if you plan container-managed tooling later |
| Isolation | Unprivileged (recommended) |

**Steps**

1. Create and start the LXC from the Proxmox UI or your own automation.
2. Enter the container console as root:

```bash
pct enter <ctid>
```

3. Run the in-container installer (installs `git`, clones the app, configures systemd):

```bash
curl -fsSLO https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/scripts/setup-container.sh
echo "c0d94051758e015572f162ff2d544340e7ae5ee85bfb34ec3ba474fcbdf77cfa  setup-container.sh" | sha256sum -c -
bash setup-container.sh
```

Preview only:

```bash
bash setup-container.sh --dry-run
```

Refresh an existing in-container install from the portal console:

```bash
updateguest update -y
```

`updateguest` with no arguments opens a menu for that update, admin account recovery, ownership repair, a service restart, and status.

or:

```bash
bash setup-container.sh --update
```

Path B does **not** create a separate NGINX LXC. Point Nginx Proxy Manager or your own reverse proxy at the container IP on port `3000`. See [PROXY.md](PROXY.md).

### What the installers configure

Both paths walk you through (or the host installer delegates to the container for):
- Node.js LXC container creation (name, ID, cores, memory, network)
- Container isolation selection, defaulting to an unprivileged LXC
- Guest room configuration with Home Assistant dashboard URLs
- Admin credentials (bcrypt hashed)
- NAS storage setup (optional) — choose one of:
  1. **NFS mount** — installs nfs-common, mounts the share, adds fstab entry
  2. **SMB/CIFS mount** — installs cifs-utils, stores credentials securely, mounts and adds fstab entry
  3. **Existing mounted directory** — best for host-mounted NAS shares bind-mounted into an unprivileged LXC
  4. **Skip** — use local storage or configure from admin panel later
- Reverse proxy setup (Path A only) — choose one of:
  1. **Nginx Proxy Manager** — prints step-by-step NPM dashboard config
  2. **New NGINX container** — creates a dedicated LXC with TLS-ready config
  3. **Skip / Manual** — configure your own proxy later

The script automatically:
- Installs Node.js and dependencies inside the container
- Creates a dedicated `guestportal` service user
- Deploys a non-root systemd service (`guest-portal.service`) for auto-restart and boot persistence
- Detects the container IP and displays it in the setup summary

Update mode prompts before changing application code, `/etc/guest-portal` ownership or state files, the systemd service, NAS upload path settings, or restarting the service.

### Optional — git checkout on the host

If you are developing or want a local copy of the scripts on the Proxmox host:

```bash
git clone https://github.com/bon1wheel636/guest-portal.git
cd guest-portal
bash setup.sh
```

This is optional. Production installs do not need git on the host.

### Access the portal
- Guest Registration: `https://guestportal.<your-fqdn>/`
- Guest Welcome Hub: `https://guestportal.<your-fqdn>/welcome.html`
- My Photos: `https://guestportal.<your-fqdn>/photo.html`
- Admin Panel: `https://guestportal.<your-fqdn>/admin.html`
- Protected Uploads: `https://guestportal.<your-fqdn>/admin/uploads`

### Post-update guest entry check
After `updateguest -y`, verify the guest entry flow before guests arrive:

```bash
curl -i http://127.0.0.1:3000/health
curl -i http://127.0.0.1:3000/guest/rooms
```

Then open `/admin.html` and confirm **Guest Entry Health** reports ready. If the local checks pass but the FQDN fails, troubleshoot DNS or reverse proxy routing before changing the app.

For UniFi guest WiFi, point the hotspot **External Portal Server** at the Guest Portal and allow the proxy in pre-authorization. Leave hotspot Password and Voucher success redirects off so the phone does not close the temporary browser before registration. See [UNIFI.md](UNIFI.md) for the Network 10.6 path. See [PROXY.md](PROXY.md) for Nginx Proxy Manager and HTTPS guidance.

---

## Troubleshooting install

### Installer stops at "Creating LXC container..." with no error

Older installer versions hid `pct create` failures. Re-run with the latest `install.sh`, which now prints the Proxmox error.

**Most common causes:**

1. **Hardcoded template version mismatch** (fixed in current installer)

The old installer targeted `debian-12-standard_12.0-1` exactly. If you only have a newer build (for example `12.12-1` or `13.1-2`), `pct create` failed silently. The current installer auto-selects the newest local `debian-13-standard` template, or falls back to `debian-12-standard`.

2. **No Debian 13 or 12 template downloaded**

```bash
pveam update
pveam available | grep -E 'debian-13|debian-12'
pveam download local debian-13-standard
pveam list local
```

2. **Storage name differs** (not `local-lvm`)

```bash
pvesm status
```

The installer auto-selects `local-lvm` or `local-zfs`. If neither exists, create container storage in Proxmox or use Path B (manual LXC + `setup-container.sh`).

3. **Wrong bridge** (default `vmbr0`)

```bash
ip -br link show type bridge
```

Re-run the installer and choose **Advanced Settings** to set the correct bridge.

4. **Container ID already in use**

```bash
pct list
```

Pick an unused ID in Advanced Settings, or delete the partial container if one was half-created.

**Manual test** (replace `100` and template/storage names with yours):

```bash
pct create 100 local:vztmpl/debian-12-standard_12.7-1_amd64.tar.zst \
  --hostname guest-portal-test \
  --cores 1 --memory 512 \
  --net0 name=eth0,bridge=vmbr0,ip=dhcp \
  --rootfs local-lvm:4 \
  --unprivileged 1
```

If that command prints an error, fix that issue before rerunning the installer.

---

### From the Proxmox host (full installer)

Use the remote installer with `--update`:

```bash
curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/install.sh -o /root/guest-portal-install.sh && env -i bash /root/guest-portal-install.sh --update <ctid>
curl -fsSLO https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/install.sh
echo "<sha256>  install.sh" | sha256sum -c -
bash install.sh --update <ctid>
```

`env -i bash` clears `HTTPS_PROXY`, `HTTP_PROXY`, and `NO_PROXY`. On a proxy-only host, download `install.sh` from the `v1.5.0` tag and run `bash install.sh --update <ctid>` with those variables set.

Or, if you have a git checkout on the host:

```bash
bash setup.sh --update <ctid>
```

### From inside the Guest Portal LXC

After install or update, the container includes an `updateguest` command. On the container console it opens a menu:

```bash
updateguest
```

Apply an update without the menu:

```bash
updateguest update -y
```

Preview the update without making changes:

```bash
updateguest update --dry-run
```

`updateguest -y` and `updateguest --dry-run` still run the update, so older commands keep working.

Reset a forgotten admin password from the same menu (**Admin account recovery**), or clear the account so `/admin.html` shows the first-run form:

```bash
updateguest admin clear -y
```

That changes the admin sign-in only. The UniFi key, portal URL, rooms, and guest visits stay. Restarting the service from the menu also clears a sign-in lockout immediately. Waiting 10 minutes clears it too.

You can run the update from the Proxmox host without entering the container:

```bash
pct exec <ctid> -- updateguest update -y
```

The menu needs a terminal. Use `pct enter <ctid>` and then `updateguest`.

`updateguest update` will:

1. Deploy the recorded commit from the root-owned mirror into `/opt/guest-portal` (not `git pull` through the checkout)
2. Run `npm install` as `guestportal`
3. Ensure upload directories and ownership are correct
4. Refresh the `updateguest` command and the login message
5. Restart the `guest-portal` service

If you see `detected dubious ownership` when running `updateguest` as root on an older script, upgrade `updateguest` from the latest repo or run:

```bash
su -s /bin/bash -c 'cd /opt/guest-portal && git pull --ff-only && npm install' guestportal
systemctl restart guest-portal
```

If `updateguest` stops with `Your local changes to the following files would be overwritten by merge: package-lock.json`, the deployed checkout has a lockfile rewritten by `npm install`. That file is generated. Discard it and pull (guest photos under `uploads/` are not touched):

```bash
su -s /bin/bash -c 'cd /opt/guest-portal && git checkout -- package-lock.json && git pull --ff-only && npm install && git checkout -- package-lock.json' guestportal
systemctl restart guest-portal
```

Do not run the checkout's `updateguest.sh`, or any other file in the checkout, as root. The service user owns that tree. Refresh the command only by running the root-owned `/usr/local/bin/updateguest` after `set-source`, or let the next `updateguest update -y` deploy it from the mirror.

Current `updateguest` does this itself. The commands above are for a container still running the older script, which retried the pull without restoring `package-lock.json`.

Root installs `updateguest` and the login message from the recorded source in `/var/lib/guest-portal/source.conf` (root-owned, mode `0600`, outside `/etc/guest-portal`), fetched into `/var/lib/guest-portal/source.git`, and never from the checkout. The URL must be `https://` with a host on the allowlist. The default allowlist is `github.com`. Add other hosts, one per line, in the root-owned file `/var/lib/guest-portal/source-hosts` (mode `0600`). That file adds hosts. `github.com` stays allowed, so you do not need to repeat it. Absolute paths, `file://`, `ssh://`, query strings, fragments, and shell metacharacters are refused. Setup records the checkout origin once, at first setup, by reading `remote.origin.url` from the git directory (not `git remote get-url`, which applies `insteadOf`). If that file is missing on an existing install, `updateguest update` and `updateguest --install-admin` refuse and `updateguest update` exits non-zero. Run `sudo updateguest set-source 'https://github.com/example/guest-portal.git' 'main'`. A file at `/etc/guest-portal/source.conf` is never adopted. 1.3.2 never wrote it, so if it exists the service user created it. Root commands warn that it is ignored, and `set-source` removes it.

### Upgrade from 1.3.2 to 1.4.0

`<CTID>` is the Guest Portal container id on the Proxmox host. Before `updateguest -y`, read the origin URL and the upstream branch as root. Do not use `runuser` and do not use `git branch --show-current` (it is empty on a detached HEAD, and it names the local branch rather than the upstream). This snippet refuses a detached HEAD, reads the literal `remote.origin.url`, and strips the remote from the upstream ref only when that remote exists. Single-quote both values when you pass them to `set-source`.

```bash
pct exec <CTID> -- bash -c 'cd / && git -c safe.directory=/opt/guest-portal -c protocol.file.allow=never -c protocol.ext.allow=never -c core.hooksPath=/dev/null --git-dir=/opt/guest-portal/.git symbolic-ref --short HEAD'
```

If that prints `HEAD` or exits non-zero, the checkout is detached. Check out a branch and stop. Otherwise, still on the Proxmox host:

```bash
pct exec <CTID> -- bash -c 'cd / && git -c safe.directory=/opt/guest-portal -c protocol.file.allow=never --git-dir=/opt/guest-portal/.git config --local --get remote.origin.url; git -c safe.directory=/opt/guest-portal --git-dir=/opt/guest-portal/.git config --local --get branch.main.merge'
```

`branch.main.merge` prints `refs/heads/main`. The branch you record is the part after `refs/heads/`. Use the real branch name if it is not `main`.

Steps 1–8 run as root inside the container. From the Proxmox host, run `pct enter <CTID>`, then run each command at that shell. Do not prefix them with `pct exec`.

1. Update the code with the 1.3.2 command, which still works for this step: `updateguest -y`
2. The very next root command records the single-quoted URL and bare branch: `updateguest set-source '<that URL>' '<that branch>'`. The URL must be `https://` and its host must be `github.com`, unless you have added the host to `/var/lib/guest-portal/source-hosts`. Adding a host there does not remove `github.com`. Do not run any other root command between these two. Do not run `--install-admin` before this step.
3. Install the new command and login message: `updateguest --install-admin`
4. Run the update again: `updateguest update -y`. This deploys the recorded tree from the root-owned mirror. It does not `git pull` as `guestportal`.
5. Verify the record is `root:root` mode `0600`: `stat -c '%U:%G %a' /var/lib/guest-portal/source.conf` prints `root:root 600`. The `branch=` line is the bare name (`main`), not `origin/main`.
6. Verify settings moved: `stat -c '%U:%G %a' /var/lib/guest-portal/settings.local` prints `root:root 644`. A `settings.local` left in `/opt/guest-portal` is not trusted. If it is a symlink, it is ignored and not followed.
7. Verify the legacy file is gone: `ls /etc/guest-portal/source.conf` should fail. If that file was present, `set-source` removed it. Do not put it back.
8. Verify the service is active: `systemctl is-active guest-portal` prints `active`.

Use `setup.sh --update` when you also need to rewrite the systemd service, fix `/etc/guest-portal` ownership, or change the NAS upload path with prompts. Use `updateguest` for routine code updates from the LXC console.

---

## 📸 Photo Storage

Guest photos are stored locally by default in `/opt/guest-portal/uploads/`. To store photos on a NAS:

### During Setup
The setup script offers NFS and SMB mount options that automatically configure the mount point, fstab entry, and upload path in the application config. For unprivileged LXCs, prefer mounting the NAS share on the Proxmox host and bind-mounting it into the container, then choose the existing mounted directory option.

### After Setup
From the admin panel under **Upload Storage Path**, you can change the upload directory to any mounted path (e.g. `/mnt/nas/guest-photos`). The directory must exist and be writable.

### Photo Management
From the admin panel **Guest Photos** section:
- Browse uploaded folders with file counts and sizes
- Download individual folders or all photos as a `.zip`
- Delete individual folders or all photos after backing up

Only photos, videos, and PDFs are accepted. Keep the NAS share dedicated to guest uploads, quota-limited, and mounted with restrictive options such as `noexec,nodev,nosuid` when possible.

See [BACKUP.md](BACKUP.md) for config backup, restore, and NAS permission checks.

---

## 🧪 Testing Checklist

- [ ] Register as a guest and test room selection
- [ ] Upload photos with a registered guest session and verify guest folders are created
- [ ] Verify `/upload` returns 401 without `X-Guest-Token`
- [ ] Verify script/code uploads are rejected
- [ ] Verify Smart Home links per room
- [ ] Log into `/admin.html` and manage rooms
- [ ] In `/admin.html`, verify Deployment Status shows app health and upload storage writable
- [ ] Use **Check Dashboard URLs** in Deployment Status to verify Home Assistant dashboard reachability
- [ ] Confirm reverse proxy headers show HTTPS after Nginx Proxy Manager is configured
- [ ] Confirm password protection on `/admin/uploads`
- [ ] Verify admin API endpoints return 401 without credentials
- [ ] Test device linking between two devices
- [ ] Extend and check out a guest session from admin panel
- [ ] Set upload path to a NAS mount and verify uploads go there
- [ ] Download guest photos as zip from admin panel
- [ ] Delete a guest photo folder from admin panel
- [ ] Reset upload path to default and verify it works
- [ ] Run `ADMIN_USER=admin ADMIN_PASS='<password>' bash test-suite.sh` to validate all endpoints
- [ ] Verify `systemctl status guest-portal` shows active
- [ ] Confirm service restarts after `systemctl restart guest-portal`
- [ ] Run remote installer dry-run: download `install.sh`, then `env -i bash /root/guest-portal-install.sh --dry-run`
- [ ] Download the tagged `install.sh`, check its SHA-256, then run `bash install.sh --dry-run`
- [ ] Use `bash setup.sh --update <ctid>` for existing installs and confirm prompts before changes
- [ ] Run `updateguest update --dry-run` inside the LXC, then `updateguest update -y` for routine code updates

---

## 📁 Key Paths (Inside Container)

| Path | Description |
|------|-------------|
| `/opt/guest-portal/` | Application code |
| `/usr/local/bin/updateguest` | Admin command: maintenance menu, update, and status |
| `/var/lib/guest-portal/settings.local` | Root-owned install directory and login-message opt-out (`GUEST_PORTAL_MOTD=0`). A copy in the checkout is migrated once and then ignored. |
| `/etc/update-motd.d/90-guest-portal` | Login note script (quiet unless an interactive root shell sources it) |
| `/etc/profile.d/guest-portal-motd.sh` | Shows the login note for interactive root shells |
| `/var/cache/guest-portal/update-check` | Cached update answer (`yes`, `no`, or `unknown`) and when it was checked |
| `/etc/guest-portal/config.json` | Admin credentials, upload path, settings |
| `/etc/guest-portal/storage.json` | Rooms and guest data |
| `/etc/guest-portal/sessions.json` | Active session codes |
| `/etc/guest-portal/guest-tokens.json` | Persistent guest tokens |
| `/opt/guest-portal/uploads/` | Guest photos (default, configurable) |
| `/mnt/nas/guest-photos/` | Guest photos (if NAS mount configured) |
| `/etc/guest-portal/.smbcredentials` | SMB credentials (if SMB mount used) |

## 🌐 Deploy to GitHub (Optional)

```bash
git tag v1.3.0
git push origin v1.3.0
```
