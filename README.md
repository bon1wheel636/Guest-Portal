# 🏠 Guest Portal

A self-hosted, mobile-friendly landing portal for guest Wi-Fi networks. Provides Smart Home access, secure photo uploads, and cross-device session continuity.

[![Version](https://img.shields.io/badge/version-1.5.0-blue.svg)](CHANGELOG.md)

---

## ✨ Features

- 🛏️ Guest registration with configurable **guest types** (overnight and day visitors) and permission-driven fields
- 🏷️ Event-scoped photo folders and gallery grouping by event name
- 📸 Photo uploads saved per guest with separate folders
- 🔁 Persistent guest sessions (overnight: 1–30 days; day visits: configurable hours)
- 📱 Device linking - guests can add phones, tablets, and laptops to their session with text codes or QR codes
- 🔐 Admin panel with:
  - Guest type configuration (visit mode, permissions, defaults)
  - Room management
  - Guest session management (view devices, extend stays, check out)
  - Admin-generated guest link codes and QR codes
  - Background image customization
  - Public portal URL setting for QR/link handoff URLs
  - Configurable upload path (supports NFS/SMB NAS mounts)
  - Guest photo preview, browsing, download (zip), and deletion
  - CSV exports for active sessions and registration history
  - Session settings (device link code expiration)
  - View & revoke session codes
- 👥 Multiple guests per room support
- 🖼️ Customizable landing page background with optional hero entry view
- 🔐 Admin panel uses a session login; scripts may still send HTTP Basic Auth
- 💾 NAS storage support (NFS/SMB mount for guest photos)
- 🧱 Proxmox LXC container deployment
- 🧪 Comprehensive test suite

---

## 🛠️ Requirements

### For Proxmox Deployment
- Proxmox host with storage and bridge access
- Debian 13 or 12 LXC template for containers (installer prefers 13)
- NGINX reverse proxy (container or manual)

### For Local Development
- Node.js (v18+ recommended)
- npm

---

## 🚀 Setup

### Proxmox production (no git on host)

Run this from a **clean root shell** on the Proxmox host. Do not export `BASH_ENV` or `ENV`. The preferred form downloads the file, then starts it with a clean environment:

```bash
curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/main/install.sh -o /root/guest-portal-install.sh && env -i bash /root/guest-portal-install.sh
```

The older one-liner still works, but `bash -c` inherits `BASH_ENV` from the current shell before `install.sh` can clear it. `install.sh` then copies that command to a temp file and re-execs it with `env -i`, keeping the validated proxy variables. The download-then-`env -i bash` form in DEPLOY.md is still the preferred start:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/main/install.sh)"
```

For a tagged release, download the installer, verify the checksum, then run it. Replace the checksum with the value published for that tag if you are installing a later release:

```bash
curl -fsSLO https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/install.sh
echo "a214e649ca1b09dcb8fdc74a91f135629d0bd07a030784d3905446e779855fe4  install.sh" | sha256sum -c -
bash install.sh
```

Useful modes, still as one line each:

```bash
curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/main/install.sh -o /root/guest-portal-install.sh && env -i bash /root/guest-portal-install.sh --dry-run
curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/main/install.sh -o /root/guest-portal-install.sh && env -i bash /root/guest-portal-install.sh --update <ctid>
bash install.sh --dry-run
bash install.sh --update <ctid>
```

`install.sh` and `setup.sh` re-exec with a reduced environment and keep `HTTPS_PROXY`, `HTTP_PROXY`, `NO_PROXY`, and the lowercase forms when each value uses only letters, digits, `.`, `-`, `_`, `:`, `/`, `@`, `%`, `,`, `[`, `]`, and `+`, and contains no control characters. `env -i` clears those proxy variables before `install.sh` starts. On a host that needs a proxy, run the downloaded file from a clean root shell with the proxy variables set.

The installer prints a standard LXC build readout. Pass `--plain`, or set `NO_COLOR`, for logs. Sample output, with placeholders only:

```
Using Default Install on node pve.example.com
PVE: pve-manager/9.0.0/placeholder  Kernel: 6.8.12-placeholder
Engine commit: aaaaaaa (aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)
Scripts commit: aaaaaaa (aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)
OS/version: debian 13
CT type: unprivileged
CT ID: <ctid>
Hostname: guest-portal
Disk: 4 GB on local-lvm
CPU cores: 1
RAM: 512 MiB
Bridge: vmbr0
IPv4: dhcp
Admin password: pending

Creating a Guest Portal LXC using the above settings

[ok] Storage local-lvm (lvmthin): 80 GiB free, 20 GiB used
[ok] Template present and valid: local:vztmpl/debian-13-standard_placeholder_amd64.tar.zst
[ok] Local settings/defaults: not saved on this host
[..] Creating LXC container <ctid>
[ok] Created LXC container <ctid>
```

A static address in that readout would show as `192.0.2.10/24`. The first summary shows the admin password as `pending` because that prompt comes later. After the prompt, passwords are `set` or `not set`. Printed hostnames, bridges, addresses, DNS, and version strings drop C0 controls, DEL, and UTF-8 C1 sequences, and they keep valid multibyte characters such as À.

Upgrade notes, if a checkout fails after this installer lands on main:

- Reduced environment: rerun from a clean root shell, and set proxy variables again if the host needs them.
- Helper re-hash: restore `scripts/lib/readout.sh` so its SHA-256 matches `MANIFEST.md`.
- Group-writable helper path: run `chmod go-w` on `scripts`, `scripts/lib`, and `scripts/lib/readout.sh`.
- MANIFEST mismatch: restore the checkout files, or copy a matching `MANIFEST.md` from the same commit. `install.sh` downloads `setup.sh`, `scripts/lib/readout.sh`, and `MANIFEST.md` from `https://raw.githubusercontent.com`, hashes them with the system `sha256sum`, and refuses to run if a SHA-256 is missing or does not match. It hashes those files again immediately before `bash` runs `setup.sh`. `GUEST_PORTAL_RAW_BASE` is ignored unless `GUEST_PORTAL_INSTALL_TEST=1`, and even then the URL must be `https://raw.githubusercontent.com`. `--branch` and that override cannot be used together. From a git checkout, keep `scripts/lib/readout.sh` and `MANIFEST.md` next to the installer. The checkout is hashed against that manifest. The helper path must stay under the script directory, with no symlink in `scripts`, `scripts/lib`, or `readout.sh`, and those paths must be owned by root or the script owner and not group- or other-writable. A lone `setup.sh` on stdin or through process substitution does not load a helper from the current directory and does not download one.

See [DEPLOY.md](DEPLOY.md) for the manual LXC path (`setup-container.sh` inside the container) and container minimums.

### Manual LXC + in-container setup

Create a Debian 13 or 12 LXC (1 CPU, 512 MiB RAM, 4 GB disk), enter it as root, then:

```bash
curl -fsSLO https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/scripts/setup-container.sh
echo "c0d94051758e015572f162ff2d544340e7ae5ee85bfb34ec3ba474fcbdf77cfa  setup-container.sh" | sha256sum -c -
bash setup-container.sh
```

### Optional host git checkout

```bash
git clone https://github.com/<your-user>/guest-portal.git
cd guest-portal
bash setup.sh
```

### What gets configured

- A Node.js LXC for the backend server
- A systemd service for automatic restarts and boot persistence
- DHCP or static IP network configuration
- Smart Home dashboard links per room, opened on the portal hostname so guests do not see the Home Assistant address
- Secure admin password hashing (bcrypt)
- NAS storage setup (optional):
  1. **NFS mount** — auto-configures NFS mount point with fstab entry
  2. **SMB/CIFS mount** — auto-configures SMB mount with stored credentials
  3. **Skip** — use local storage or configure from admin panel later
- Reverse proxy options (Path A / host installer):
  1. **Nginx Proxy Manager** — step-by-step NPM dashboard instructions
  2. **New NGINX container** — creates a dedicated LXC with auto-configured config
  3. **Skip / Manual** — configure your own proxy later
- The reverse proxy must append to `X-Forwarded-For` and must not pass a client-supplied value through unchanged. Otherwise a guest can spoof the address used for the UniFi client IP match. Generic nginx:

```nginx
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
```

## 📄 Documentation

- [Deployment Guide](DEPLOY.md)
- [UniFi Guest WiFi Guide](UNIFI.md)
- [Reverse Proxy and HTTPS Guide](PROXY.md)
- [Backup and Restore Guide](BACKUP.md)
- [Roadmap](ROADMAP.md)
- [Changelog](CHANGELOG.md)
- [Code Review Findings](CODE_REVIEW_FINDINGS.md)

### Application Pages

| Page | Path | Description |
|------|------|-------------|
| Guest Registration | `/` | Room selection, stay length, device linking |
| Guest Welcome Hub | `/welcome.html` | Stay hub: greeting, Smart Home, upload, device linking |
| Guest Smart Home | `/guest/home` | Proxied room dashboard with kiosk kept on |
| My Photos | `/photo.html` | Guest gallery for uploads during the current stay |
| Admin Panel | `/admin.html` | Deployment status, room/session/guest management, settings |

---

## 🔐 Security

- All admin API endpoints require the admin session cookie from the `/admin.html` sign-in form. HTTP Basic Auth remains available for scripts
- Cryptographically secure token generation (`crypto.randomBytes`)
- `/admin.html` uses a session login form. The session cookie is HttpOnly. Sign out clears that session
- Rate limiting on all routes (200 req/min)
- Node listens on `127.0.0.1` by default. Set `listenHost` when the reverse proxy is on another host, and set `trustedProxy` to that proxy address. An upgraded config with no `listenHost` still listens on every interface and logs a warning until you set `listenHost` and allow TCP 3000 only from the reverse proxy
- `trustedProxy` stays loopback-only unless it is set. On upgrade, `updateguest update` asks for the proxy IP or CIDR when the key is missing. Skip or a non-interactive run keeps loopback-only. Set it later with `updateguest update --trusted-proxy <ip/cidr>`. The value must be a proxy address or CIDR (`/16` or stricter for IPv4, `/32` or stricter for IPv6). Catch-all ranges, unspecified addresses, and zone IDs are refused. An invalid stored value is ignored at startup and the portal trusts loopback only
- First-run admin setup requires the install token in `/etc/guest-portal/setup-token` unless the request is direct loopback on the box with no `Forwarded`, `X-Forwarded-*`, or `X-Real-IP` header
- Input validation prevents XSS and path traversal attacks
- Guest uploads require an active visit. The browser sends the HttpOnly `guestToken` cookie. Registration sets that cookie and does not return the token in the JSON body. API clients may send the same token in `X-Guest-Token`
- When UniFi is configured, registration and resume require a controller-verified guest client whose listed IP matches the requester. Resume also requires the guest name. A device-link code still opens a visit on another phone
- UniFi TLS pinning checks the certificate fingerprint before the API key is sent. A configured pin is used even when skip-verify is on. If an upgraded install still skips verification and has no pin, startup and Admin Settings warn that the API key would be sent over unverified TLS. Capture the controller fingerprint from Admin Settings before relying on that connection
- Guest uploads allow photos, videos, and PDFs only; scripts, archives, executables, and macro documents are rejected
- Admin deployment status checks cover app health, upload storage writability, reverse proxy headers, and optional dashboard URL reachability. Dashboard URL checks decode IPv4-compatible, SIIT-mapped, NAT64, 6to4, and Teredo addresses, then connect to the IP that was resolved and validated while keeping the original Host header and TLS server name
- HTTPS reverse proxies: Guest Portal trusts loopback unless `trustedProxy` lists the proxy address, and keeps file download URLs same-origin relative paths so Chrome does not block mixed-content downloads; see [PROXY.md](PROXY.md)
- The reverse proxy must append to `X-Forwarded-For` (`proxy_add_x_forwarded_for`) and must not pass a client-supplied value through unchanged. Otherwise a guest can spoof the address used for the UniFi client IP match. See the reverse proxy note above
- The Smart Home iframe keeps `allow-scripts` with `allow-same-origin` because the dashboard is proxied on the portal origin and Home Assistant needs both. That pair is acceptable only while the frame stays on this origin. Tightening the sandbox means serving the dashboard on a separate origin
- Session codes are one-time and time-limited
- Guest tokens for persistent sessions with expiration dates
- HTTPS support with TLS 1.2+, HSTS, and security headers (via nginx config)
- Graceful shutdown on SIGTERM/SIGINT

---

## Tests and CI

GitHub Actions runs on every pull request and on pushes to `main`. The workflow (`.github/workflows/ci.yml`) grants `contents: read` and does not use repository secrets. It has three jobs: **node** (`npm test` on Node.js 20), **shell** (shellcheck on the installer and test scripts, plus `scripts/test-nas-quoting.sh` and `scripts/test-trusted-proxy.sh`), and **integration** (`test-suite.sh` against a server started in the job).

```bash
npm test
```

`npm test` runs the Node scripts in `scripts/test-*.js`.

The HTTP suite needs a running server. Locally, with the server already running:

```bash
ADMIN_USER=admin ADMIN_PASS='<password>' bash test-suite.sh
```

This covers registration, token-authenticated uploads, admin authentication, session management, and admin features. Without `ADMIN_PASS`, admin mutation tests are skipped and unauthenticated admin rejection is still tested.

The admin command and login message are covered without a running server:

```bash
bash scripts/test-admin-cli.sh
```

The LXC build readout helper is covered with placeholder values only:

```bash
bash scripts/test-readout.sh
```

---

## 🔑 Admin Password Setup

There are **three ways** to set up the admin password:

### Option 1: Proxmox Setup Script (Production)
When running `bash setup.sh` on a Proxmox host, you'll be prompted to set the admin username and password. This is the recommended method for a new install.

On a container that already has an admin account, open the portal console and run `updateguest`. Choose **Admin account recovery** to set a new username and password, or to clear the account so `/admin.html` shows the first-run form. That recovery leaves the UniFi key, portal URL, rooms, and guest visits in place. `updateguest admin clear -y` does the clear without the menu.

Useful setup modes:
```bash
bash setup.sh --dry-run
bash setup.sh --update <ctid>
```
Dry run shows the selected install/update plan without changing containers, files, services, or mounts. Update mode detects an existing container and prompts before changing code, service files, app state ownership, NAS upload path, or restarting the service.

Inside the LXC, routine code updates can also use `updateguest` (see [DEPLOY.md](DEPLOY.md)).

### Option 2: Local Setup Script (Development)
```bash
bash setup-local.sh
```
This interactive script prompts for admin credentials and creates the configuration files. It replaces `config.json`, so use it for a local checkout, not for the portal container.

### Option 3: First-Run Web Setup
If no admin password is configured, visiting `/admin.html` will show an **Initial Admin Setup** form. Paste the token from `/etc/guest-portal/setup-token` when the page is opened through the reverse proxy. Direct loopback on the portal host can complete setup without pasting the token. The token file is mode 0600 and is deleted after the first successful setup.

## Admin commands

Inside the container, `updateguest` is the admin command. It is installed at `/usr/local/bin/updateguest` and works from any directory. With no arguments, in a terminal, it opens the existing maintenance menu. Without root it prints a short message and re-runs the same arguments through sudo.

```bash
updateguest
updateguest help
updateguest --help
updateguest --version
updateguest status
updateguest update -y
updateguest update --dry-run
updateguest update --no-restart
updateguest admin clear -y
updateguest repair -y
updateguest restart -y
updateguest uninstall -y
updateguest set-source 'https://github.com/example/guest-portal.git' 'main'
```

`update`, `status`, `admin`, `repair`, `restart`, `uninstall`, `set-source`, `version`, and `help` are the subcommands. Flags after a subcommand are passed through unchanged. `--dry-run`, `--no-restart`, and `-y` / `--yes` still mean what they meant before. Guest photos and `/etc/guest-portal` are not removed by an update. `uninstall` removes only the admin command and the login message.

The install directory is `GUEST_PORTAL_DIR` in `/var/lib/guest-portal/settings.local`. That file is not committed. Root owns it, mode `0644`, and it is not group- or other-writable. Root does not read or chmod a `settings.local` inside the checkout. An old checkout copy is migrated once if it is a regular file with safe contents. A symlink is ignored. The command does not follow a symlink to the state file or to its directory. If the value is missing or not a safe absolute path, the command uses `/opt/guest-portal`. Copy `settings.local.example` when you want to start the file by hand. Install and update create it when it is missing and do not overwrite values already there. A root run ignores `GUEST_PORTAL_SETTINGS`, `GUEST_PORTAL_DEFAULT_DIR`, and `GUEST_PORTAL_UPDATE_CACHE`.

Install and update refresh `/usr/local/bin/updateguest` and the login message from a root-owned mirror, never from the checkout. The service user owns the checkout and its `.git` (it can even turn `.git` into a gitfile), so root does not trust the working tree, `.git`, git HEAD, or the checkout's `remote.origin.url`. There is no checkout fallback: when `.git` exists (file or directory) the mirror is used, and otherwise nothing is installed. The install source is recorded in `/var/lib/guest-portal/source.conf`, which is `root:root`, mode `0600`, outside `/etc/guest-portal`, and never part of any `chown -R`. The URL must be `https://` and the host must be on the allowlist (default `github.com`; extra hosts in `/var/lib/guest-portal/source-hosts` are added, and `github.com` stays allowed). Path segments of `..` are refused. Absolute paths, `file://`, query strings, fragments, and shell metacharacters are refused. The service user cannot delete or replace it. Setup records the checkout's origin URL and branch there once, at first setup only (`--install-admin --record-source`, passed only by the first install). On an existing install a missing record is never re-created: `updateguest --install-admin` and `updateguest update` refuse until you run `updateguest set-source <url> <branch>` as root. 1.3.2 never wrote `/etc/guest-portal/source.conf`. If that file exists, the service user wrote it: it is never read or adopted, root commands warn that it is ignored, and `updateguest set-source` removes it. Root fetches only the recorded URL, once per update, into `/var/lib/guest-portal/source.git`, and installs blobs of the commit that matches `git ls-remote` of that URL. `ls-remote` and every root git call run from `/` under `env -i` with only `PATH`, `HOME`, and `LANG`, so no checkout `insteadOf` or `http.proxy`, no `GIT_*` or proxy variables, and no system or global git config apply. Checkout `core.sshCommand`, `core.fsmonitor`, and hooks are not run. A local commit that was not pushed is not installed. `set-source` accepts only an `https://` URL whose host is on the allowlist. A host or branch cannot start with `-`. `set-source` stores `origin/main` as `main` only when a remote named `origin` exists. A prefix of any other remote that exists in the checkout is refused, so pass the bare branch name. If the record is missing, or the checkout origin differs from it, the update is refused: the service still restarts, but the command exits non-zero and does not print `Update complete.` Network git calls are limited to 30 seconds. The command is installed as `root:root` mode `0755`. A same-named file that is not a Guest Portal file is left alone. A command named `update` is not installed. A failed refresh is a warning and the service still restarts.

A container that is still on the 1.3.1 `updateguest` command does not install the login message or `settings.local` on the first `updateguest -y`. That old command performs the update itself. After it finishes, run `sudo updateguest --install-admin` once, but only after `sudo updateguest set-source <url> <branch>`. Until a source is recorded, `updateguest -y` and `--install-admin` both refuse and install nothing. See the 1.3.2 to 1.4.0 upgrade steps in DEPLOY.md.

## Login message

An interactive root shell prints a short note:

- the app version from `package.json`
- `guest-portal` service state from a local `systemctl is-active` check
- whether an update is available: `yes`, `no`, or `unknown`, plus how old that answer is
- the `updateguest update`, `updateguest status`, and `updateguest help` commands

Login does not contact the network. `updateguest status` and `updateguest update` refresh a cache file, and the note reads only that file. If the cache is missing, the note says `unknown`. The note does not print hostnames, addresses, ports, tokens, or secrets. If anything fails, it prints nothing.

The note is installed at `/etc/update-motd.d/90-guest-portal` and `/etc/profile.d/guest-portal-motd.sh`, both `root:root`. The profile snippet is what prints. It runs only for an interactive root **login** shell, the kind that reads `/etc/profile`. A non-login shell does not print it. That includes `bash -c`, a plain `su`, and `pct exec`. Use `pct enter` or an SSH login when you want to see it. Install and update refresh both files. `updateguest uninstall` removes them.

Hide it by setting this in `settings.local`:

```bash
GUEST_PORTAL_MOTD=0
```

---

## 📸 Photo Storage & Management

Guest photos are stored locally by default in `/opt/guest-portal/uploads/` in production. You can change the storage path from the admin panel under **Upload Storage Path** to point to an NFS or SMB mount on a NAS.

Guest uploads are intentionally limited to photos, videos, HEIC/HEIF phone images, and PDFs. Guests can also **leave a typed note for hosts** on the Welcome page (thank-yous, memories, etc.) without uploading a file. For handwritten notes, they can upload a photo or PDF rather than a Word/Pages document or script-capable file.

### NAS Setup
- **During install:** The setup script offers to configure an NFS or SMB mount automatically
- **After install:** Set the upload path from the admin panel to any mounted directory

### Photo Management
From the admin panel **Guest Photos** section:
- **Browse** uploaded folders with file counts, sizes, timestamps, and image previews
- **Download** individual files (same-origin fetch, safe behind HTTPS), a folder, or all photos as a `.zip`
- **Delete** individual folders or all photos after backing up

Behind Nginx Proxy Manager or another TLS-terminating proxy, set **Public portal URL** to your HTTPS guest hostname (not the internal `http://` Node address) so QR links and handoffs stay on `https://`. NPM forwards `X-Forwarded-Proto` by default; confirm **HTTPS detected** on **Deployment Status** after proxy changes.

Admin guest records can also be exported as CSV from the **Guests** tab:
- Active guest sessions
- Registration history

---

## 💻 Local Development

To run the portal locally without Proxmox:

```bash
# Install dependencies
npm install

# Option A: Use the setup script (recommended)
bash setup-local.sh

# Option B: Start server and set up via web UI
npm start
# Then visit http://localhost:3000/admin.html to create admin account
```

Access the portal at `http://localhost:3000`

---

## License

Guest Portal is **dual-licensed**:

| Use | License |
|-----|---------|
| Personal, hobby, homelab, charity, education, and other **non-commercial** use | [PolyForm Noncommercial 1.0.0](LICENSE) — free |
| **Commercial** use (paid hosting, resale, SaaS, revenue-generating hospitality deployments, etc.) | Separate agreement — see [COMMERCIAL-LICENSE.md](COMMERCIAL-LICENSE.md) |

Commercial licenses may include fees and/or royalties. Without a signed commercial agreement, you may not monetize or commercially deploy this software.

**Note:** Releases published under MIT before this change remain under MIT for those tagged versions.
