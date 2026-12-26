# 📜 Changelog

All notable changes to this project will be documented here.

---

## [Unreleased]

## [1.5.0] - 2026-12-26

### Added
- One-time admin setup token in `/etc/guest-portal/setup-token` (mode 0600). First-run web setup requires that token when the request arrives through the reverse proxy. Direct loopback setup on the box still works. The token is deleted after the first successful setup.
- Configurable `listenHost` (new installs default to `127.0.0.1`) and `trustedProxy` (default `loopback`).
- UniFi TLS certificate verification, optional SHA-256 fingerprint pinning, and an explicit `unifiTlsInsecure` opt-out for self-signed consoles.
- Signed `unifiClient` cookie after `/guest/s/<site>/` so registration and resume never trust a JSON MAC alone. The cookie is issued only when the requester IP matches the UniFi client `ipAddress`, unless `unifiAllowNatClientIp` is explicitly true.
- Content Security Policy and related headers from Node for direct hits. Nginx remains the main source of HSTS and framing headers.
- Node unit tests for security helpers, dashboard URL allowlisting, UniFi TLS defaults, and archiver zip output.
- The GitHub Actions shell job also runs `scripts/test-nas-quoting.sh` and `scripts/test-trusted-proxy.sh`.

### Changed
- Guest registration and resume require a controller-verified UniFi client when UniFi is configured. A client-supplied MAC is rejected unless it matches the signed landing cookie and the controller currently lists that client. If the controller cannot be reached, the portal fails closed with a guest-facing message. Resume requires the registered guest name. A device-link code remains the path for another phone.
- New installs set `requireVerifiedUnifiClient` to true in `setup.sh` and `config.template.json`. `setup-local.sh` still writes false for local development only and prints that this config must never be used in production.
- Dashboard URL checks refuse `127.0.0.0/8`, `0.0.0.0/8`, `169.254.0.0/16`, `::1`, `::`, `fe80::/10`, IPv4-mapped forms of those addresses, and decimal IPv4 hosts. They also decode IPv4-compatible, SIIT-mapped, NAT64 well-known, NAT64 local-use `64:ff9b:1::/48`, 6to4 `2002::/16`, and Teredo `2001::/32` addresses, then connect to the IP that was resolved and validated.
- Overnight guest-type defaults no longer include Smart Home. An admin can turn it on per type.
- New bcrypt hashes use cost 12. Existing hashes still verify.
- `adminSessionTimeoutMinutes` now controls the admin session cookie lifetime (default 12 hours).
- Device-link codes are 16 hex characters (8 random bytes) and stay single-use.
- Guest pages keep the visit token in an HttpOnly cookie. API clients may still send `X-Guest-Token`, and the server validates that header the same way.
- New admin passwords must be at least 12 characters. Existing hashes still sign in.
- Admin sign-in lockout is stored in `/etc/guest-portal/login-failures.json` (mode 0600) and survives a restart.
- Browser handoff codes are single-use once the real browser claims them.
- `script-src` and `style-src` no longer allow `'unsafe-inline'`. Portal pages load scripts and styles from same-origin files. Remaining style changes use the CSSOM.
- Guest `POST /register` sets the HttpOnly visit cookie and no longer returns the token in the JSON body. Admin registration still returns a token for the admin panel. API clients may still send `X-Guest-Token`.
- The room iframe is sandboxed with `allow-scripts allow-same-origin allow-forms allow-modals`. That pair is acceptable only while the dashboard is proxied on the portal origin. Tightening the sandbox means serving the dashboard on a separate origin.
- IPv4-mapped, IPv4-compatible, and SIIT `trustedProxy` values are stored as the embedded IPv4 address. A mapped prefix shorter than `/112` is refused, so `/97` through `/111` cannot trust every IPv4 client.
- CORS allows only the configured public portal origin.
- Dashboard URL checks fetch only the configured Home Assistant origins or `dashboardUrlAllowlist`, and they refuse loopback and link-local addresses.
- Event names are limited to letters, numbers, spaces, and basic punctuation. CSV export prefixes formula cells with `'`.
- `archiver` is 8.x. Admin zip downloads still use the zip directory layout.
- Rate limiting runs before JSON parsing, and JSON bodies are limited to 64kb.
- README documents the 200 requests/minute limit that the code already used.
- Secret files under `/etc/guest-portal` are created with umask 077, directory mode 0700, and file mode 0600. Updates repair existing modes.

### Upgrade notes
- **Listen address.** New installs write `listenHost: "127.0.0.1"`. A reverse proxy on another host cannot reach that listener. Set `listenHost` to the portal LXC address (example `192.0.2.10`) and `trustedProxy` to the proxy address (example `192.0.2.8`), then restart `guest-portal`. Restrict TCP 3000 to that proxy. Existing configs that never stored `listenHost` keep listening on every interface so a remote proxy does not go dark on update. The service logs a startup warning, and `updateguest update` prints the one-time `listenHost` change and a firewall example that allows TCP 3000 only from the reverse proxy (example `192.0.2.8`). Set `listenHost` when you are ready to lock that down.
- **Trust proxy.** The default stays loopback-only. Unique-local addresses are no longer trusted automatically. When an upgraded config has no `trustedProxy`, `updateguest update` asks for the reverse proxy IP or CIDR on an interactive terminal. Empty input or `skip` keeps loopback-only and warns that a proxy on another host can lock out LAN admin access, apply rate limits to the proxy as one client, and break Secure cookies or HTTPS detection. A non-interactive run, including `--yes`, keeps loopback-only and prints the same warning plus `updateguest update --trusted-proxy <ip/cidr>`. Closed stdin or five refused answers also keep loopback-only. `setup.sh`, `updateguest`, and the server share one validator. It refuses unspecified addresses, zone IDs, prefixes shorter than `/16` for IPv4 or `/32` for IPv6, and any range that covers all of IPv4 or all of IPv6, including dotted forms such as `::ffff:0.0.0.0/96` and `::0.0.0.0/96`. Mapped, compatible, and SIIT forms are converted to IPv4, and a mapped prefix shorter than `/112` is refused. A value Express cannot compile is refused. If a stored `trustedProxy` is invalid, startup logs a warning and trusts loopback only. An install that already set a valid `trustedProxy` is left unchanged.
- **UniFi client verification.** After UniFi is configured, guests must land through `/guest/s/<site>/` so the portal can verify the phone with the controller. Registration that only posts a MAC is rejected. The portal also requires the requester IP to match the controller `ipAddress`. The reverse proxy must append to `X-Forwarded-For` (`proxy_add_x_forwarded_for`) and must not pass the client's value through, or that IP match can be spoofed. Resume needs the guest name. If guests reach the portal through NAT and the controller lists a different address, set `unifiAllowNatClientIp` to true. Resume fails closed if the controller is unreachable.
- **UniFi TLS.** New installs verify the console certificate. Existing installs that already have `unifiConsoleUrl` and no `unifiTlsInsecure` keep skip-verify so a self-signed console still works. The process and Admin Settings show a warning when the API key would be sent over unverified TLS with no pin. Use **Capture and save controller fingerprint** in Admin Settings, or `POST /admin-api/unifi/capture-pin`, to store the controller SHA-256 pin. A configured fingerprint is always checked, including when skip-verify is on.
- **First-run setup.** Open `/admin.html` on the portal host, or paste the token from `/etc/guest-portal/setup-token`. The installer prints that path. Delete is automatic after setup succeeds.
- **Overnight Smart Home.** Newly seeded overnight types start with Smart Home off. Existing saved guest types keep the permissions already stored.
- **Uploads.** Guest pages send the HttpOnly visit cookie. API clients may send `X-Guest-Token`. Query-string `?token=` is rejected.
- **Restore.** After extracting a config backup, `chmod 700 /etc/guest-portal` and `chmod 600` the secret files. See [BACKUP.md](BACKUP.md).
- **Install.** Use the `curl | bash` one-liner, or download the tagged `install.sh`, check its SHA-256, then run it. The installer downloads the pinned release tarball, refuses to extract it unless the SHA-256 matches the hash in `install.sh`, and runs the extracted `setup.sh` with a clean environment. See the README.
- **Admin password.** New passwords must be at least 12 characters. Existing shorter passwords still sign in until they are changed.

### Fixed
- HTTP Basic Auth on admin APIs uses the same sign-in lockout as `/admin-api/login`.
- Guest `POST /register` rejects a room that is not in `guestData.rooms`.
- `POST /guest/link-code` uses `getGuestSession()`, so an expired stay cannot mint a code.
- Legacy unauthenticated `POST /session` is removed.
- Cookie `Secure` and generated origins use `req.secure`, trusted proxy data, and the stored public portal URL.
- Admin background uploads check magic bytes, matching guest uploads.
- UniFi landing no longer issues a client cookie for a MAC whose controller IP does not match the requester.
- Resume no longer returns a visit for an empty JSON body.
- A configured UniFi certificate fingerprint is checked at TLS connect, including self-signed consoles and skip-verify.
- Dashboard URL checks close the remaining loopback, unspecified, mapped, and `fe80::/10` bypasses, including IPv4-compatible, SIIT-mapped, NAT64, 6to4, and Teredo forms. The reachability check connects to the validated address and keeps the original Host header and TLS server name.
- New in-container installs write `listenHost`, `trustedProxy`, `requireVerifiedUnifiClient`, and `unifiTlsInsecure`. The Smart Home proxy strips portal cookies and auth headers. The rate limiter skips a guest token only after the token validates.
- Dashboard URL checks decode `::ffff:0:0:0:7f00:1` and refuse the embedded loopback address.
- The rate limiter skips a dashboard cookie only after that dashboard session validates.
- Fresh `setup.sh` installs validate the reverse proxy address before saving `trustedProxy`. A refused or skipped address no longer writes `listenHost` by itself. Interactive setup re-prompts until the address is valid, the user skips, stdin closes, or five refused answers, then leaves the lockout warning. A non-interactive refusal leaves `listenHost` and `trustedProxy` unchanged.
- The Guests tab lists a pending device-link or handoff code without throwing when the code has no guest object.
- `/guest/home` sends an unauthenticated visitor to `/index.html` instead of the missing `/guest/index.html`.
- The trusted-proxy cover list refuses `::ffff:0:0:0:0/96` as its own prefix, separate from the SIIT `::ffff:0:0:0/96` bytes.
- `setup.sh` passes NAS mount paths as positional arguments and rejects control characters before writing fstab.
- First-run loopback setup is refused when proxy headers are present. Installers delete a stale `setup-token` after writing `adminHash`.
- Admin `escapeHtml` encodes `"` and `'`. Dashboard links are limited to `http` and `https`.
- Installer password prompts require at least 12 characters.
- NAS IP, share, and mount path are passed into `pct exec` as base64 or environment values.
- SMB credential files are created with `install -m 600`.
- `guest-portal.service` sets `UMask=0077`.
- `install.sh` is a verify-then-run bootstrap. It unsets imported functions and aliases, unsets `BASH_ENV` and `ENV`, resets `PATH`, downloads the pinned release tarball into a temp directory, checks the tarball SHA-256 before extracting, and removes that directory on exit, failure, or interrupt. Setup runs only after that hash matches. It runs the extracted `setup.sh` under `env -i` with stdin closed, so leftover pipe bytes cannot become answers. The launch keeps `HTTPS_PROXY`, `HTTP_PROXY`, `NO_PROXY`, and the lowercase forms when the value uses only letters, digits, `.`, `-`, `_`, `:`, `/`, `@`, `%`, `,`, `[`, `]`, and `+`, and has no control characters. A value that fails that check is dropped with a warning before the tarball download.
- The caller environment is assumed trusted. Unsetting functions, absolute tool paths, and bash builtins are defense-in-depth for a root shell that already controls `BASH_ENV`.
- The release must upload `Guest-Portal-v1.5.0.tar.gz`, built by `scripts/build-release-tarball.sh` from the tree without `install.sh`. The build sets modes from the git index, so the hash does not depend on the builder umask. CI rebuilds that tarball under umask 022 and umask 077 and fails if either SHA-256 differs from the pin in `install.sh`. `RELEASING.md` lists the build, hash check, and upload steps.
- Setup prompts, including the trusted-proxy prompt, read only from `/dev/tty`, and only after that device opens. Without a terminal, setup warns and continues on the non-interactive path. `updateguest` prompts use the same terminal rule.
- The proxy prompt stops when the terminal closes, and it stops after five refused answers. A closed or non-interactive run warns and leaves the previous listen and trust settings unchanged. The shell CI job installs npm packages before the trusted-proxy checks and fails if a step hangs.

## [1.4.3] - 2026-12-26

Patch release. The Proxmox installer keeps the same prompts, defaults, and `pct create` flags, and prints a standard LXC build readout.

### Changed
- `scripts/lib/readout.sh` is the shared LXC build readout helper. `setup.sh` prints a Guest Portal figlet banner, the Default, Advanced, or Update mode line, PVE version and kernel, engine and scripts commit SHAs, one line per chosen setting, validated storage/template/defaults lines, and hourglass in-progress steps. The banner art is built into the helper. An inherited `READOUT_BANNER_ART` is ignored.
- `--plain` and `NO_COLOR` print the same readout with no emoji and no colour, for logs.
- Secrets are never written by the readout. The first summary shows the admin password as `pending`. After that prompt, the admin password and SMB password are shown only as `set` or `not set`.
- `install.sh` downloads `setup.sh`, `scripts/lib/readout.sh`, and `MANIFEST.md` from `https://raw.githubusercontent.com`, and it refuses to run setup.sh if a SHA-256 is missing or does not match. Hash checks use `/usr/bin/sha256sum` and a bash comparison, with `PATH` set to `/usr/sbin:/usr/bin:/sbin:/bin` and `umask 077`. The files are hashed again immediately before `setup.sh` runs. `GUEST_PORTAL_RAW_BASE` is accepted only when `GUEST_PORTAL_INSTALL_TEST=1` and the URL is `https://raw.githubusercontent.com`. `--branch` and that override cannot be used together.
- `setup.sh` loads that helper only from the real directory that holds the script. It resolves the path with `readlink -f`, requires the helper to stay under that directory, rejects a symlink in `scripts`, `scripts/lib`, or `readout.sh`, and refuses a helper or parent directory that is group- or other-writable or not owned by root or the script owner. A git checkout is hashed against `MANIFEST.md` before the helper is sourced, and hashed again immediately before `source`. It clears `gp_readout_lib` before that lookup and does not source a helper from the caller's working directory, `/dev/fd`, a pipe, or an inherited `gp_readout_lib`. A lone piped `setup.sh` stops and tells the user to use `install.sh` or a git checkout. The `v1.4.0` bootstrap pin does not contain the helper, so it is not downloaded from that ref.
- Run the installer from a clean root shell. At startup, `install.sh` and `setup.sh` re-exec with a minimal environment, unset `BASH_ENV` and `ENV`, and drop imported functions so `source` and `command` cannot be replaced. The re-exec keeps `HTTPS_PROXY`, `HTTP_PROXY`, `NO_PROXY`, and the lowercase forms when the value uses only letters, digits, `.`, `-`, `_`, `:`, `/`, `@`, `%`, `,`, `[`, `]`, and `+`, and has no control characters. A value containing `$` or `;` is dropped.
- Readout lines strip C0 controls and DEL from printed values, and strip UTF-8 C1 sequences. Valid multibyte characters such as À stay intact. Git SHA lookup ignores `GIT_DIR` and `GIT_WORK_TREE`.
- The admin password and SMB password are passed to `pct exec` on stdin, then unset. Secret reads, the password compare, hashing, and masking keep `bash -x` off until the secret is unset. The SMB temp file is removed even when the mount step fails.
- Completion lines print the hostname, container address, and admin username with `printf '%s'`, so a typed `\033` is not turned into an escape.
- Upgrade notes: if the reduced environment drops a needed variable, rerun from a clean root shell and set proxy variables again. If the helper re-hash fails, restore `scripts/lib/readout.sh` to match `MANIFEST.md`. If the helper path is group-writable, run `chmod go-w` on `scripts`, `scripts/lib`, and `scripts/lib/readout.sh`. If `MANIFEST.md` does not match the checkout, restore the files from the same commit.
- Unused summary icons and the unused `msg_info` and `msg_ok` stubs are removed from `setup.sh`. The readout replaces those message helpers before any install step runs.
- The Local settings/defaults line checks whether `/var/lib/guest-portal/settings.local` exists as a regular file.
- Runtime values still come from the installer prompts. DHCP stays the default, with optional static addressing. The untracked `settings.local` file is unchanged. README samples use placeholders only (`example.com`, RFC 5737 addresses, `<ctid>`).

---

## [1.4.2] - 2026-12-26

### Added
- GitHub Actions CI on pull requests and pushes to `main` (`.github/workflows/ci.yml`). The `node` job runs `npm test` on Node.js 20. The `shell` job runs shellcheck. The `integration` job runs `test-suite.sh` against a server started in the job with a throwaway admin account. The workflow grants `contents: read` and does not use secrets.
- GitHub Actions in that workflow are pinned to full commit SHAs, with the version tag as a trailing comment. The shell job also runs shellcheck on `scripts/motd/guest-portal-motd` and `scripts/motd/guest-portal-profile.sh`.

### Behavior change
- Interactive prompts now use `read -r`, so backslashes in typed input (passwords included) are kept literally instead of being stripped.

### Changed
- Guest Smart Home opens `/guest/home` on the portal hostname instead of the stored Home Assistant URL. That page proxies only the assigned dashboard, keeps kiosk on, and sends History, Map, and other Home Assistant UI paths back to the room dashboard. The real dashboard address stays in admin room settings and is not sent to the guest browser.
- UniFi hotspot landing is the external portal redirect (`/guest/s/<site>/` to registration). Hotspot password or voucher success URLs authorize the phone first, and iOS and Android then close the temporary captive browser before a guest can open the page. Live hostnames and VLAN addresses stay in the gitignored site note.
- UniFi and Home Assistant setup notes now match Network 10.6 on UniFi OS 5.1 and Home Assistant Core 2026.10: external portal pre-authorization to the reverse proxy only, local dashboard links, and guest-only Kiosk Mode. Live hostnames and VLAN addresses stay in the gitignored site note.

### Fixed
- **Open in Safari or Chrome** now carries a visit code in the URL (`/guest/continue/...` and `?c=`). Captive browsers were dropping the path, so the real browser opened registration again. The registration page claims that code instead of showing the form. Android no longer uses an `intent://` URL.
- Admin Check Out now turns off UniFi internet before it ends the visit. A missing client used to count as success, so the portal session disappeared while the phone kept access. Checkout stops if UniFi cannot unauthorize that MAC, and the panel says so.
- Dashboard URL checks request the page with GET, the same method a browser uses. A HEAD probe was treated as success for any status under 500, so Home Assistant's 405 Method Not Allowed showed as reachable.
- **Open in Safari or Chrome** keeps the guest session that was just created. The new browser opens `/guest/continue/...` and signs into that visit instead of showing registration again. A phone that is already in Safari or Chrome authorizes in place.
- Bump `express` to 4.22.3, `multer` to 2.4.0, `body-parser` to 1.20.8, `qs` to 6.16.1, `proxy-addr` to 2.0.8, and `brace-expansion` to 2.1.7 via `npm audit fix`. Clears the critical `proxy-addr` IPv4-mapped IPv6 spoofing advisory, the multer upload denial-of-service issues, the `qs` array-limit and `isBuffer` issues, and the remaining `brace-expansion` denial-of-service advisories. `npm audit` is clean after the lockfile update.
- `updateguest` fast-forwards when `npm install` has rewritten `package-lock.json` in the deployed checkout. The retry used to restore only installer scripts, so the pull aborted again on the lockfile and the container stayed on the old commit. Known lockfile and installer drift is discarded before pull; any other tracked files that still block the merge are restored once, while `uploads/` is left in place. `package-lock.json` is restored again after `npm install` so the next update starts from a clean tree. Container setup and `setup.sh --update` do the same restore.
- Bump transitive `body-parser` to 1.20.6 and `brace-expansion` to 2.1.4 via `npm audit fix` (clears the reported low DoS in Express JSON parsing and high DoS in archiver's glob matching).
- Multi-file guest uploads that share an original filename (or land in the same millisecond) no longer collide in `.incoming` staging. Staging names now include a random hex segment, and finalize errors only clean up files still in staging so already-stored photos are not deleted.
- Public `GET /guest/rooms` no longer returns smart-home `dashboardUrl` values (registration only needs room names). Unauthenticated `GET /admin-api/rooms` now requires admin auth, so internal dashboard links cannot bypass `smartHomeControls`.
- First-run `POST /admin-api/setup` no longer allows concurrent requests to both succeed during `bcrypt.hash`; a second caller gets HTTP 409 while setup is in progress, preventing a last-writer-wins admin takeover on fresh installs.
- Reserved `General` event-slug checks are now case-insensitive (`general` / `GENERAL` / `general!!!`), and folder-slug collision detection folds case too. On case-insensitive NAS mounts (SMB), those names previously aliased the shared untagged folder or a sibling event's folder, so admin merge/rename could move every guest's untagged photos or another event's uploads.
- Disabling or deleting a guest type no longer restores that session's registration-time `permissionsSnapshot`. Effective permissions fall back to the restricted set (no upload / Smart Home / gallery), matching the hardening contract so an admin lockdown cannot be undone by disabling the type.
- Legacy `GET /session/:code` no longer consumes **device-link** codes. Probing that route (or the registration page falling back to it after `/guest/link-device` rate-limits/errors) previously deleted valid QR/link codes and returned an empty HTTP 200, so second-device linking failed until a new code was generated.
- Overnight (and other `tagPhotosToEvent`) registration no longer silently drops an optional `eventName`. The picker already sent the field for photo grouping / welcome prefill; the server now persists it and creates "+ Add new event" names the same way required day-personal registration does.
- Admin guest-type reorder now requires every type ID exactly once. Duplicate IDs in the order array previously passed the length check and permanently dropped the omitted type from `storage.json` (hard delete; worse than the soft-disable DELETE path).
- Guest upload folder lookup no longer uses a substring `includes(guestId)` match. A visitor could register with a display name that embeds another guest's id (spaces are allowed; they become hyphens in the stay folder), upload files, and have those files appear in the victim's gallery (and be deletable/retagable by the victim) because the victim's folder scan matched the attacker's stay folder. Lookup now requires the trailing `-guestId-YYYY-MM-DD` stay-folder segment.
- Case-only event renames (e.g. `Birthday Party` → `birthday party`) no longer mass-rename guest photos to `*-merged-*` on case-insensitive NAS/SMB volumes. The rename path treated the same directory as a merge target, so every file looked like a basename conflict. Disk rename now also runs before metadata is updated so a failed folder move cannot orphan photos under the old slug.
- Guest uploads now honor `eventName` even when the file parts precede that field in the multipart body (the welcome hub FormData order). Files are staged under `.incoming` and moved after multer finishes parsing, so event tags no longer silently fall back to General.
- Event names that sanitize to the reserved `General` upload folder (`***`, `...`, `General!!!`, etc.) can no longer be created or renamed into; merging/renaming legacy General-slug events updates metadata only and no longer moves every guest's untagged photos.
- Renaming one of two events that already share an upload folder slug is now metadata-only, so the shared photos stay with the sibling instead of being moved away (the recovery path suggested by the merge collision error).
- Admin upload download/delete path checks no longer use bare `startsWith` on the uploads directory prefix. Encoded traversal such as `..%2Fuploads` or `..%2Fuploads_evil` previously could zip or recursively delete the uploads root (including backgrounds) or sibling directories that share the `/uploads` path prefix.
- Persist helpers (`saveGuestData` / tokens / sessions / config) serialize async writes and stringify JSON at write time (not when `save*` is scheduled), so concurrent mutations cannot interleave corrupting truncates or lose the latest in-memory state on disk.
- Event create/rename now rejects names that share an upload folder slug with another event (e.g. `Hello World` vs `Hello-World`); merge also refuses when a sibling event already shares the source slug, so admin merge cannot move another event's photos.

### Added
- Guest type **Requires event at registration** lets hosts require an event or leave it optional. Day Visitor — Personal still requires one by default; uncheck the setting for guests who are just visiting. Overnight stays stay optional. Existing types keep their previous requirement until the host changes it.
- Landing page **Already registered?** reopens this phone's visit when the UniFi hotspot sent a client MAC, or accepts a device link code. Name-only lookup is not used, so two guests with the same name cannot take each other's stay.
- Admin **Rooms & Portal** can edit a room's dashboard URL. Guests already in that room get the new link the next time they open the welcome hub.
- Admin Sign out clears the session cookie on HTTPS and returns to the sign-in form. A password saved by the old browser prompt no longer keeps the page signed in.
- `updateguest` with no arguments opens a maintenance menu: update, admin account recovery, ownership repair, restart, and status. `updateguest update -y` runs the update. `updateguest -y` and `updateguest --dry-run` still update. Admin recovery changes only the sign-in account and leaves UniFi settings, rooms, and guest visits in place.
- Admin sign-in is a session form with a Sign out button. API calls still accept HTTP Basic Auth. Checking a guest out, ending the visit from registration history, or purging an expired session turns off that phone's UniFi internet access. The guest list shows whether internet is on, and **Turn Off Internet** revokes it without ending the portal visit. Extending a stay updates the UniFi time limit.
- Room dashboard links open `/guest/home` in a new tab from the welcome hub. The admin room list still shows the stored Home Assistant URL for hosts.
- After a UniFi registration, **Open in Safari or Chrome** carries the visit into the phone's real browser and authorizes that client for internet access until checkout. The console URL, optional site id, and API key are saved in Admin **Settings** and stay out of git. **Continue in this window** authorizes without leaving the temporary browser.
- `GET /guest/s/<site>/` accepts the UniFi external-portal redirect and sends the guest to registration. The registration page stores the client MAC and access-point fields in `sessionStorage` for a later authorize call.
- Guest **text notes for hosts** — `GET/PUT/DELETE /guest/note` with `leaveGuestNote` permission; one editable note per stay stored in `storage.json`; admin list/delete via `/admin-api/guest-notes`; Welcome hub textarea UI and Guests tab in admin.
- Guest gallery **re-tag** — `PATCH /guest/uploads/:eventSlug/:filename` moves uploads between event folders; UI on `photo.html` when `tagPhotosToEvent` is allowed.
- Admin Events tab **merge** action with confirmation dialog; uses existing `mergeIntoId` API.
- Integration tests for guest re-tag, re-tag 403 for business type, and admin event merge.
- Hero registration **modal overlay** on the landing page when a background image is configured.
- Admin **Events** tab with list, create, rename, and delete (`/admin-api/events`).
- Registration **event picker** (`<select>`) populated from host-created events; optional for overnight guests, required for day-personal.
- Session `permissionsSnapshot` on registration and admin type change; restricted fallback when a guest type is missing or disabled.
- Integration tests for event subfolder upload, legacy sessions, day-personal registration, delete 403, and scoped delete with duplicate basenames.
- Deprecation header on legacy unscoped `/guest/uploads/:filename` routes (409 when path is ambiguous).
- Configurable **guest types** with visit modes (`overnight` / `day`) and per-type permission checkboxes in Admin → Guest Types.
- Default guest types: Overnight Guest, Day Visitor — Personal, and Day Visitor — Business (seeded on first run).
- Public `GET /guest/guest-types` and admin CRUD/reorder APIs for guest types.
- Permission enforcement on guest upload, gallery, delete, and device-link routes; `/guest/validate` returns effective permissions.
- Event names in `storage.json` with event-scoped upload subfolders under each stay folder; gallery groups by event.
- Hero landing on `/` when a background image is configured (Register button + device link code entry).
- Admin can change a guest's type on an active session; CSV exports include guest type and visit mode columns.
- Tests for guest types, permission 403s, validate permissions, guest type changes, and hero markup.

### Changed
- Photo gallery **event tabs** filter uploads by event; move-to-event controls use labeled fieldsets.
- Guests can **clear an event tag** by moving a file to **No event** (`clearEvent: true` / General folder).
- Admin guest sessions and Storage photo browser show registered and per-file event names.
- Hero landing **Register** opens a modal dialog instead of scrolling to a form below the fold.
- `photo.html` gallery download/delete uses scoped upload URLs from the list response.
- Admin `PATCH` guest session: clearing `guestTypeId` simulates legacy sessions; switching to overnight extends checkout when it would otherwise expire too soon.
- Guest type hardening sprint marked complete in ROADMAP; Events UX is next in the sprint queue.
- Registration (guest and admin) uses a guest type picker with permission-driven fields (room, stay length, event).
- `welcome.html` and `photo.html` show/hide sections based on resolved guest type permissions.
- Day visitors use hour-based session TTL from `defaultDayVisitHours`.
- Rate limit raised to 200 requests/minute so the integration test suite completes reliably.
- Legacy sessions without `guestTypeId` behave as the default overnight type.
- Admin Overview now includes Guest Entry Health for `/health`, `/`, `/guest/rooms`, `/welcome.html`, `/photo.html`, and guest room count.
- Admin Guest Photos now includes image previews and per-file upload metadata.
- CSV exports for active guest sessions and registration history.
- Device link code responses now include a same-origin link URL and QR SVG for easier second-device setup, including admin-generated codes for active guest sessions.
- Admin Settings now includes a public portal URL so generated QR/link handoff URLs use the configured FQDN instead of localhost or an IP.
- Device link code expiration is configurable in Admin Settings and applies to guest- and admin-generated QR/link codes.
- Guest welcome hub at `/welcome.html` with Smart Home link, inline upload, device linking, and Welcome | My Photos navigation.
- First-stay tutorial modal on the welcome hub after registration.
- Returning-device recognition via `/guest/validate` and registration responses (`returningDevice` flag).
- Guest-scoped upload APIs: `GET /guest/uploads`, `GET /guest/uploads/:filename`, and `DELETE /guest/uploads/:filename`.
- Guest photo gallery on `/photo.html` with per-file delete for mistaken uploads.
- Reverse proxy/HTTPS guide for Nginx Proxy Manager, split DNS, DNS challenge certificates, and generic security headers.
- Backup and restore guide for `/etc/guest-portal`, local uploads, NAS-backed uploads, and permission checks.
- Authenticated deployment status endpoint and admin panel view for app health, upload storage, reverse proxy headers, app data counts, and optional dashboard URL reachability checks.
- `setup.sh --dry-run` and `setup.sh --update [ctid]` flows for safer install planning and existing-container updates.
- Test coverage for unauthenticated admin mutations, token-required uploads, token-authenticated PDF uploads, and code upload rejection.
- Admin guest management: register guests on behalf of visitors, view registration history separately from active sessions, remove history entries, purge inactive history, change guest room affiliation, clear linked devices, purge expired sessions, and check out guests.
- In-container `updateguest` command for routine git pull, dependency refresh, and service restart from the LXC console.
- Remote Proxmox install via `install.sh` (no git on host) and in-container `setup-container.sh` for manual LXC installs.
- Installer auto-detects Proxmox templates, prefers Debian 13, and falls back to Debian 12 (replacing hardcoded `12.0-1`).

### Changed
- Post-registration and return visits now land on `/welcome.html` instead of `/photo.html`.
- Guest greeting copy distinguishes first visits ("We're glad you're here") from recognized return devices ("Welcome back").
- Device link codes and QR codes now honor the configured expiration time instead of a hardcoded 30-minute window.
- Admin Settings no longer shows a non-functional auto-logout timeout; signing out is documented for HTTP Basic Auth.
- Device link code expiration setting renamed and clarified in the admin panel.
- Admin panel reorganized into tabs: Overview, Rooms & Portal, Guests, Photos & Storage, and Settings.
- `updateguest` now runs git and npm as the `guestportal` service user to avoid dubious ownership errors when invoked as root.
- Guest upload UI now documents that phone photos, videos, HEIC/HEIF images, and PDF letters are allowed while code, scripts, archives, and macro documents are blocked.
- Guest upload UI now shows per-file validation, upload progress, and inline success/error messages.
- Proxmox setup now defaults to an unprivileged app LXC, installs the app under `/opt/guest-portal`, and runs `guest-portal.service` as a dedicated `guestportal` user.
- NAS setup now supports existing mounted directories for host-managed NAS mounts and verifies upload paths as the runtime service user.
- Existing-install updates now prompt before code updates, app state ownership fixes, service rewrites, NAS upload path changes, and service restarts.
- Production dependencies updated to clear current `npm audit --omit=dev --audit-level=moderate` findings.
- `.gitignore` expanded to keep runtime uploads, local config, credentials, generated archives, certificates, and temporary files out of version control.
- Deployment status and admin panel now distinguish registration history from active guest sessions instead of showing a misleading "registered guests" total.

### Security
- Guest uploads are restricted by MIME type, file extension, file count, file size, and file signature checks.
- Rejected upload files are removed after validation failure.

### Fixed
- Admin event merge/rename no longer deletes guest photos when the target event folder already has the same filename; conflicting source files are kept with a unique `-merged-<hex>` suffix.
- Guest registration now loads rooms from public `/guest/rooms` instead of `/admin-api/rooms`, so room lists work when reverse proxies protect admin API paths.
- Setup scripts now update `adminUser` and `adminHash` on reinstall when credentials are entered during setup, instead of preserving a stale default `admin` username from an existing `config.json`.
- Admin panel Overview and Settings tabs now show the configured HTTP Basic Auth username.
- Re-running `setup-container.sh` on an existing install now detects configured rooms and admin credentials, keeps them by default, and offers review/replace/reset options instead of requiring re-entry.
- Existing installs now show a recovery menu with rebuild, targeted admin/room/guest resets, permission repair, and code-only update options.
- `setup-container.sh` and `updateguest` now run git/npm as the `guestportal` user, bootstrap missing helper scripts from GitHub when needed, and refresh outdated `updateguest` commands before updating.
- `updateguest` now discards local changes to installer scripts before `git pull`, avoiding failures after curl bootstrap downloads into the repo checkout.
- Installer script cleanup before `git pull` now skips files not yet tracked in the current checkout and removes untracked bootstrap copies that would block the update.
- Rebuild install now preserves uploaded photos when requested, fixes app checkout ownership before `npm install`, and reports clone/install failures clearly.

---

## [1.4.0] - 2026-12-13

### Added
- Admin command `updateguest` runs from any directory. With no arguments it still opens the maintenance menu. `updateguest help`, `updateguest --help`, and `updateguest --version` print usage or the app version. If the shell is not root, the command says so and re-runs itself through sudo with the same arguments. The install directory comes from `GUEST_PORTAL_DIR` in `/var/lib/guest-portal/settings.local`, and falls back to `/opt/guest-portal`. That file stays `root:root` mode `0644`. Install and update refresh the command only from a verified root-owned mirror of the recorded source, and they do not replace a same-named file that is not Guest Portal's. A bare `update` command is not installed. `MANIFEST.md` lists the 1.4.0 admin-command files with sizes and SHA-256.
- Login message for interactive root login shells. It shows the app version, whether `guest-portal` is active, and whether an update is available (`yes`, `no`, or `unknown`) from a cached check and the age of that check. Login does not use the network. `updateguest status` and `updateguest update` refresh the cache. `GUEST_PORTAL_MOTD=0` in `settings.local` hides the message. `updateguest uninstall` removes the command and the login message and leaves guest data in place. The note is not shown from a non-login shell.

### Fixed
- `settings.local` moved to `/var/lib/guest-portal/settings.local` (`root:root`, mode `0644`). Root does not chmod or chown a copy in the checkout. An old regular file is migrated once without following a symlink. The update-check cache is not written through a symlink.
- A container still running the 1.3.1 `updateguest` does not install the login message or `settings.local` on the first `updateguest -y`, because that old command runs the update. Run `sudo updateguest set-source <url> <branch>` first. Then `sudo updateguest --install-admin` installs them. Until a source is recorded, a second `updateguest -y` and `--install-admin` both refuse.
- Refreshing the admin command no longer copies `/usr/local/bin/updateguest` onto itself, and a failed refresh does not skip the service restart. Root installs `updateguest` and the login note only from a root-owned mirror of the recorded source, never from the checkout, its `.git`, git HEAD, or the checkout's origin URL or `insteadOf` rules. The checkout fallback and the git-HEAD trust rule are removed, and `.git` as a file (gitfile) no longer bypasses the mirror. `updateguest --install-admin` now requires the app checkout like every other command.
- The recorded source moved from `/etc/guest-portal/source.conf` to `/var/lib/guest-portal/source.conf`, a root-owned directory that is never `chown -R`'d to the service user. A file left in `/etc/guest-portal/source.conf` is never adopted: it is ignored with a warning, and `set-source` removes it. The checkout origin is recorded only at first setup (`--install-admin --record-source`). On an existing install a missing record is refused, not re-recorded. `updateguest set-source` is the only way to change it, and it rejects hosts and branches that start with `-` and any user or token in an https URL. The 1.3.2 to 1.4.0 upgrade in DEPLOY.md reads the literal origin URL and the upstream ref as root (`--git-dir`, `symbolic-ref`, `config --local --get`) and refuses a detached HEAD. Values passed to `set-source` are single-quoted. `set-source` accepts only an allowlisted `https://` URL (default host `github.com`), stores `origin/main` as `main` only when a remote named `origin` exists, and writes `source.conf` as mode `0600`. Root no longer executes checkout scripts: install and refresh use `/usr/local/bin/updateguest` or a download into a new directory under `/var/lib/guest-portal`. `updateguest update` deploys the verified tree from the root-owned mirror instead of `git pull` as the service user. Admin password hashing runs as `guestportal` from `/` using a root-owned node binary, with `NODE_OPTIONS` and `NODE_PATH` cleared, and only a bcrypt hash is accepted back. Admin config and session files are replaced with `mktemp` and `mv -T` and are not opened with `>`.
- `updateguest update` copies the verified tree with relative paths from `find -printf '%P'`, fails if any copy fails, and removes leftover `deploy.*` directories. After a successful copy it moves the checkout HEAD to that commit with filters and hooks off, deletes files removed upstream, and restores `package-lock.json` from the new commit. Status then reports no update. Bootstrap downloads of `updateguest.sh` and `setup-prompts.sh` are pinned to `v1.4.0` (override with `GUEST_PORTAL_BOOTSTRAP_REF`, a 40-character commit SHA or a `vX.Y.Z` tag; branch names are refused) and must match the SHA-256 in `MANIFEST.md`. Files removed upstream are deleted even when the name contains a newline or non-ASCII bytes. A destination that is a directory or anything other than a regular file or symlink fails the deploy. Download errors are shown. `/var/lib/guest-portal/source-hosts` adds hosts and `github.com` stays allowed. Source URLs with a `..` path segment are refused.
- Root git runs under `env -i` with only `PATH`, `HOME`, and `LANG`, and `ls-remote` runs from `/`, so checkout config and `GIT_*` or proxy variables cannot affect it. A fetch or update from a mismatched source is refused: the service still restarts, the command exits non-zero, and it no longer prints `Update complete.` The atomic file writer sets mode and owner on the temp file before the rename and never chmods the destination path. Network git calls time out.

---

## [1.3.2] - 2026-12-13

### Security
- Bump direct `multer` from 2.4.0 to 2.5.0 (`^2.5.0`) and transitive `body-parser` from 1.20.8 to 1.20.9 with `npm audit fix` (no `--force`). `body-parser` 1.20.9 stays inside Express 4.22.3's `~1.20.5` range.
- Reachable crash fix for `body-parser` [GHSA-27r3-jxmh-p828](https://github.com/advisories/GHSA-27r3-jxmh-p828) (CVE-2026-111181). A gzip or other compressed JSON body with trailing bytes crashed the process. `express.json()` inflates compressed bodies before the rate limiter, so any JSON request could hit it. 1.20.9 returns an error for that payload and the process stays up. A normal compressed registration still succeeds.
- `multer` [GHSA-q7qp-rjg7-q26m](https://github.com/advisories/GHSA-q7qp-rjg7-q26m) (CVE-2026-113872): an aborted upload can crash the process when an asynchronous `fileFilter` is still pending. Guest and admin filters are synchronous, so that path is not hit today; 2.5.0 removes the vulnerable library code.
- Deferred to a separate `archiver` 8 upgrade: moderate `glob` [GHSA-c6wh-w8c3-cv3g](https://github.com/advisories/GHSA-c6wh-w8c3-cv3g) (CVE-2026-144291) on `glob` 8.1.0 via `archiver` 6, `archiver-utils`, and `zip-stream`. `glob` 14.0.6 is not a compatible override for `archiver-utils`'s `glob` 8 `sync` API, and `npm audit fix` only clears the advisory by installing breaking `archiver` 8. Admin zip downloads use `readdir-glob` and do not pass `glob` ignore patterns, so the brace-bypass is not on the request path.

---

## [1.3.1] - 2026-11-28

### Fixed
- Chrome **Insecure download blocked** behind HTTPS reverse proxies: trust one private-network proxy hop (`trust proxy`), keep upload/download URLs relative, serve attachment downloads with `Content-Disposition` and `X-Content-Type-Options: nosniff`, and route admin per-file saves through same-origin `fetch` → blob instead of navigation to a downgraded `http://` origin.
- QR and device-link URLs upgrade a stored `http://` **Public portal URL** to `https://` when the incoming request is HTTPS (for example when the admin saved the internal Node listener address but guests use the NPM hostname).

---

## [v1.3.0] - Persistent Guest Sessions & Device Linking

### Added
- Persistent guest sessions with configurable checkout dates (1-30 days, default 7)
- Device linking system - guests can add multiple devices to their session
- Admin guest session management panel (view, extend stays, check out)
- Multiple guests per room support with separate tokens and upload folders
- Background image upload/management from admin panel
- First-run admin setup via web UI
- Local development setup script (`setup-local.sh`)
- Comprehensive test suite (`test-suite.sh`)

### Security
- XSS prevention with `escapeHtml()` function
- Path traversal protection with input sanitization
- Input validation on all user-facing endpoints
- One-time session codes (invalidated after use)

### Fixed
- Session revoke endpoint using correct request parameter
- Deployment documentation paths corrected

---

## [v1.2.0] - Frontend Enhancements & Security Hardening

### Added
- One-time use enforcement for session codes
- Admin-defined session expiration now respected in backend
- Health check endpoint `/health`
- Dark mode toggle with system preference detection
- Photo preview gallery in guest upload view
- Current upload directory display in Admin Panel
- Update-safe deployment detection in setup script

### Changed
- Improved guest session handling and cleanup
- Setup script preserves existing config and storage files

## [v1.0.0] - Initial Release

### Added
- Full guest registration system with local cookie/device tracking
- Room-specific Smart Home dashboard linking
- Photo upload feature with name-date based folder creation
- Admin UI for room management (add, update, delete)
- Secure bcrypt-protected admin upload viewer
- LXC deployment script for Proxmox with static IP and bridge setup
- Optional NGINX reverse proxy configuration
- GitHub Pages-ready documentation index
- Session code generation (`POST /session`) and retrieval (`GET /session/:code`)
- Guest cross-device session linking using 6-character codes
- Admin panel enhancements:
  - View and revoke session codes
  - Set session code expiration time
  - Configure upload base directory path
- UI enhancements in `index.html`, `photo.html`, and `admin.html`
- Backend updates in `server.js` to support all new APIs

---

## [v0.9.5] - Pre-Release Candidate

- Included all final features for test packaging and staging

---

## [v0.9] - Baseline Upload

- Initial version with:
  - Registration form
  - Photo uploads per guest/date
  - Smart Home room routing
  - Admin login and room editor
