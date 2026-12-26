#!/usr/bin/env bash
# Exercise scripts/lib/readout.sh with fake placeholder values only.
# No Proxmox host, no live settings file, and no secrets.

set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
readout="${root}/scripts/lib/readout.sh"
fail=0

note() {
  printf '%s\n' "$*" >&2
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local label="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    note "FAIL ${label}: missing ${needle}"
    fail=1
  fi
}

assert_absent() {
  local haystack="$1"
  local needle="$2"
  local label="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    note "FAIL ${label}: found ${needle}"
    fail=1
  fi
}

assert_mask() {
  local value="$1"
  local expect="$2"
  local label="$3"
  local got
  got="$(readout_mask_secret "$value")"
  if [[ "$got" != "$expect" ]]; then
    note "FAIL ${label}: expected ${expect}, got ${got}"
    fail=1
  fi
  if [[ -n "$value" && "$got" == *"$value"* ]]; then
    note "FAIL ${label}: mask leaked the secret"
    fail=1
  fi
}

plain_out="$(bash "$readout" --plain)"
assert_contains "$plain_out" "Guest Portal" "plain banner name"
assert_contains "$plain_out" "|  _ \\ ___  _ __| |_ __ _| |" "plain banner is Guest Portal figlet"
helper_src="$(cat "$readout")"
# The banner art and helper text must name this app. A derived-from credit
# comment is the only allowed mention of another product.
helper_without_credit="$(printf '%s\n' "$helper_src" | grep -Eiv 'derived from' || true)"
banner_and_demo="$plain_out"$'\n'"$helper_without_credit"
if printf '%s' "$banner_and_demo" | grep -Eiq 'lubelogger|lube logger|garage'; then
  note "FAIL banner or helper still names another product"
  fail=1
fi
if printf '%s' "$helper_src" | grep -Fq '/ /   __  __/ /_  ___'; then
  note "FAIL helper still contains copied banner art from another product"
  fail=1
fi
if [[ "$plain_out" != *"____                 _     ____"* ]]; then
  note "FAIL plain banner art does not match Guest Portal"
  fail=1
fi
assert_contains "$plain_out" "Using Default Install on node pve.example.com" "plain mode line"
assert_contains "$plain_out" "PVE: pve-manager/9.0.0/placeholder  Kernel: 6.8.12-placeholder" "plain host line"
assert_contains "$plain_out" "Engine commit: aaaaaaa (aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)" "plain engine sha"
assert_contains "$plain_out" "Scripts commit: aaaaaaa (aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)" "plain scripts sha"
assert_contains "$plain_out" "Script commit: aaaaaaa (aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)" "plain sha"
assert_contains "$plain_out" "OS/version: debian 13" "plain os"
assert_contains "$plain_out" "CT type: unprivileged" "plain type"
assert_contains "$plain_out" "CT ID: <ctid>" "plain ctid"
assert_contains "$plain_out" "Hostname: guest-portal" "plain hostname"
assert_contains "$plain_out" "Disk: 4 GB on local-lvm" "plain disk"
assert_contains "$plain_out" "CPU cores: 1" "plain cores"
assert_contains "$plain_out" "RAM: 512 MiB" "plain ram"
assert_contains "$plain_out" "Bridge: vmbr0" "plain bridge"
assert_contains "$plain_out" "IPv4: dhcp" "plain ipv4"
assert_contains "$plain_out" "IPv6: off" "plain ipv6"
assert_contains "$plain_out" "Nesting: enabled" "plain nesting"
assert_contains "$plain_out" "Admin password: pending" "plain admin password pending"
assert_absent "$plain_out" "Admin password: not set" "plain admin password is not claimed unset yet"
assert_contains "$plain_out" "Creating a Guest Portal LXC using the above settings" "plain creating"
assert_contains "$plain_out" "[ok] Storage local-lvm (lvmthin): 80 GiB free, 20 GiB used" "plain storage"
assert_contains "$plain_out" "[ok] Template present and valid:" "plain template"
assert_contains "$plain_out" "[ok] Local settings/defaults: not saved on this host" "plain defaults"
assert_contains "$plain_out" "[..] Creating LXC container <ctid>" "plain wait"
assert_contains "$plain_out" "[ok] Created LXC container <ctid>" "plain created"
assert_absent "$plain_out" "✔️" "plain has no check emoji"
assert_absent "$plain_out" "⏳" "plain has no hourglass"
assert_absent "$plain_out" $'\033[' "plain has no colour"

nocolor_out="$(NO_COLOR=1 bash "$readout")"
assert_contains "$nocolor_out" "[ok] Created LXC container <ctid>" "NO_COLOR uses plain marks"
assert_contains "$nocolor_out" "Guest Portal" "NO_COLOR still prints the app name"
assert_contains "$nocolor_out" "|  _ \\ ___  _ __| |_ __ _| |" "NO_COLOR still prints Guest Portal figlet"
assert_absent "$nocolor_out" "✔️" "NO_COLOR has no check emoji"
assert_absent "$nocolor_out" $'\033[' "NO_COLOR has no colour"

# Captured stdout is not a terminal, so plain mode turns on without --plain.
nontty_out="$(env -u NO_COLOR bash "$readout")"
assert_contains "$nontty_out" "[ok] Created LXC container <ctid>" "non-TTY uses plain marks"
assert_absent "$nontty_out" "✔️" "non-TTY has no check emoji"
assert_absent "$nontty_out" "⏳" "non-TTY has no hourglass"
assert_absent "$nontty_out" $'\033[' "non-TTY has no colour"

fancy_out="$(env -u NO_COLOR TERM=xterm READOUT_FORCE_FANCY=1 bash "$readout")"
assert_contains "$fancy_out" "Using Default Install on node pve.example.com" "fancy mode line"
assert_contains "$fancy_out" "💻 OS/version: debian 13" "fancy os icon"
assert_contains "$fancy_out" "🆔 CT ID: <ctid>" "fancy id icon"
assert_contains "$fancy_out" "✔️ Storage local-lvm" "fancy check"
assert_contains "$fancy_out" "⏳ Creating LXC container <ctid>" "fancy wait"
assert_contains "$fancy_out" "✔️ Created LXC container <ctid>" "fancy done"

# Secret helper must never echo the value.
# shellcheck source=lib/readout.sh
# shellcheck disable=SC1091
source "$readout"
masked="$(readout_mask_secret "super-secret-api-key-value")"
empty="$(readout_mask_secret "")"
if [[ "$masked" != "set" ]]; then
  note "FAIL mask set: ${masked}"
  fail=1
fi
if [[ "$empty" != "not set" ]]; then
  note "FAIL mask empty: ${empty}"
  fail=1
fi
if [[ "$masked" == *"super-secret"* ]]; then
  note "FAIL mask leaked the secret"
  fail=1
fi

assert_mask "" "not set" "empty secret"
assert_mask "x" "set" "short secret"
assert_mask "ab" "set" "two-character secret"
# shellcheck disable=SC2016
assert_mask 'p@$$w0rd!&*()[]{}|;<>?' "set" "special-character secret"
assert_mask $'tab\tsecret' "set" "secret with tab"
assert_mask 'quote"and'\''tick' "set" "secret with quotes"
assert_mask 'slash\\and space' "set" "secret with slash and space"
assert_mask '🔑token' "set" "secret with emoji"
assert_mask $'line1\nline2' "set" "secret with newline"

# A masked line printed by the helper must not contain the raw secret.
# shellcheck disable=SC2016
special='p@$$w0rd!&*()[]{}|;<>?'
masked_line="$(readout_setting "" "Admin password" "$(readout_mask_secret "$special")")"
assert_contains "$masked_line" "Admin password: set" "masked setting line"
assert_absent "$masked_line" "$special" "masked setting hides special secret"
assert_absent "$plain_out" "$special" "demo does not print a sample secret"
assert_absent "$plain_out" "super-secret" "demo does not print a sample token"

# Storage helper with a stub pvesm. Values are placeholders.
stub_dir="$(mktemp -d)"
trap 'rm -rf "$stub_dir"' EXIT
cat > "${stub_dir}/pvesm" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "Name Type Status Total Used Available Percent"
printf '%s\n' "local-lvm lvmthin active 104857600 20971520 83886080 20.00%"
EOF
chmod 755 "${stub_dir}/pvesm"
storage_line="$(PATH="${stub_dir}:$PATH" readout_storage_line "local-lvm")"
assert_contains "$storage_line" "local-lvm (lvmthin):" "storage name and type"
assert_contains "$storage_line" "free" "storage free"
assert_contains "$storage_line" "used" "storage used"

# Git SHA helper against this repository.
sha_line="$(readout_git_sha "$root")"
full="$(git -C "$root" rev-parse HEAD)"
assert_contains "$sha_line" "$full" "git sha full"

# A preset READOUT_SH_LOADED must not skip loading the helpers.
guard_out="$(
  READOUT_SH_LOADED=1 bash -c 'source "$1"; declare -F readout_init >/dev/null && printf loaded' \
    bash "$readout"
)"
if [[ "$guard_out" != "loaded" ]]; then
  note "FAIL guard with READOUT_SH_LOADED preset: ${guard_out}"
  fail=1
fi

# Failing and long-output pveversion stubs. Both run under pipefail.
pve_stub="${stub_dir}/pveversion"
cat > "$pve_stub" <<'EOF'
#!/usr/bin/env bash
exit 2
EOF
chmod 755 "$pve_stub"
fail_pve="$(
  PATH="${stub_dir}:$PATH" bash -c 'set -euo pipefail; source "$1"; readout_pve_version' \
    bash "$readout"
)"
if [[ "$fail_pve" != "unavailable" ]]; then
  note "FAIL failing pveversion: ${fail_pve}"
  fail=1
fi

cat > "$pve_stub" <<'EOF'
#!/usr/bin/env bash
# Many lines so a first-line reader closes the pipe and can SIGPIPE us.
i=0
while [[ "$i" -lt 5000 ]]; do
  printf 'pve-manager/9.0.0/placeholder line %s\n' "$i"
  i=$((i + 1))
done
EOF
chmod 755 "$pve_stub"
long_pve="$(
  PATH="${stub_dir}:$PATH" bash -c 'set -euo pipefail; source "$1"; readout_pve_version' \
    bash "$readout"
)"
if [[ "$long_pve" != "pve-manager/9.0.0/placeholder line 0" ]]; then
  note "FAIL long-output pveversion: ${long_pve}"
  fail=1
fi

# Installer wiring: helper is sourced, secrets are masked, pct create stays.
setup="${root}/setup.sh"
if ! grep -q 'scripts/lib/readout.sh' "$setup"; then
  note "FAIL setup.sh does not source scripts/lib/readout.sh"
  fail=1
fi
if ! grep -q 'readout_banner' "$setup"; then
  note "FAIL setup.sh does not print the readout banner"
  fail=1
fi
if ! grep -q 'readout_mask_secret' "$setup"; then
  note "FAIL setup.sh does not mask secrets"
  fail=1
fi
if ! grep -q 'pct create' "$setup"; then
  note "FAIL setup.sh lost pct create"
  fail=1
fi
if ! grep -q -- '--features nesting=1' "$setup"; then
  note "FAIL setup.sh lost nesting=1"
  fail=1
fi
if ! grep -q 'ip=dhcp' "$setup"; then
  note "FAIL setup.sh lost the DHCP default"
  fail=1
fi
if grep -n 'echo.*ADMIN_PASS' "$setup" | grep -v 'readout_mask_secret' | grep -v 'ADMIN_PASS_B64' | grep -v 'ADMIN_PASS_CONFIRM' >/dev/null; then
  note "FAIL setup.sh echoes ADMIN_PASS"
  fail=1
fi
if grep -q 'echo.*smb_pass' "$setup"; then
  note "FAIL setup.sh echoes smb_pass"
  fail=1
fi

install="${root}/install.sh"
if ! grep -q 'scripts/lib/readout.sh' "$install"; then
  note "FAIL install.sh does not download the readout helper"
  fail=1
fi
if grep -Fq 'f "./scripts/lib/readout.sh"' "$setup"; then
  note "FAIL setup.sh still loads the helper from the current directory"
  fail=1
fi
if grep -q 'var_repo_raw}/scripts/lib/readout.sh' "$setup"; then
  note "FAIL setup.sh still downloads the helper from the bootstrap pin"
  fail=1
fi

# A planted helper in the caller directory must not be sourced. The
# installer runs as root, so cwd is not a trusted helper location.
plant="$(mktemp -d)"
mkdir -p "${plant}/scripts/lib"
cat > "${plant}/scripts/lib/readout.sh" <<'EOF'
printf 'PLANTED_READOUT_HELPER\n'
readout_init() { :; }
EOF
plant_out=""
if ! plant_out="$(cd "$plant" && TERM=xterm bash "$setup" --plain 2>&1)"; then
  :
fi
if [[ "$plant_out" == *"PLANTED_READOUT_HELPER"* ]]; then
  note "FAIL setup.sh sourced a planted helper from the current directory"
  fail=1
fi
if [[ "$plant_out" != *"Guest Portal"* ]]; then
  note "FAIL checkout setup.sh did not load the helper next to the script"
  fail=1
fi

# Piped setup.sh has no script directory. It must refuse, even when the
# caller directory contains a planted helper.
piped_out=""
if ! piped_out="$(cd "$plant" && TERM=xterm bash -s -- --plain < "$setup" 2>&1)"; then
  :
fi
if [[ "$piped_out" == *"PLANTED_READOUT_HELPER"* ]]; then
  note "FAIL piped setup.sh sourced a planted helper from the current directory"
  fail=1
fi
if [[ "$piped_out" != *"Use install.sh or a git checkout"* ]]; then
  note "FAIL piped setup.sh did not tell the user to use install.sh or a git checkout"
  fail=1
fi
procsub_out=""
if ! procsub_out="$(cd "$plant" && TERM=xterm bash <(cat "$setup") --plain 2>&1)"; then
  :
fi
if [[ "$procsub_out" == *"PLANTED_READOUT_HELPER"* ]]; then
  note "FAIL process-substituted setup.sh sourced a planted helper from the current directory"
  fail=1
fi
if [[ "$procsub_out" != *"Use install.sh or a git checkout"* ]]; then
  note "FAIL process-substituted setup.sh did not tell the user to use install.sh or a git checkout"
  fail=1
fi

# An exported gp_readout_lib must not bypass the helper check.
lone_dir="$(mktemp -d)"
cp "$setup" "${lone_dir}/setup.sh"
exported_helper="${plant}/scripts/lib/readout.sh"
check_exported_helper() {
  local label="$1"
  local out="$2"
  if [[ "$out" == *"PLANTED_READOUT_HELPER"* ]]; then
    note "FAIL ${label} sourced an exported gp_readout_lib helper"
    fail=1
  fi
  if [[ "$out" != *"Use install.sh or a git checkout"* ]]; then
    note "FAIL ${label} did not refuse an exported gp_readout_lib"
    fail=1
  fi
}
piped_export_out=""
if ! piped_export_out="$(cd "$plant" && gp_readout_lib="$exported_helper" TERM=xterm bash -s -- --plain < "$setup" 2>&1)"; then
  :
fi
check_exported_helper "piped setup.sh" "$piped_export_out"
procsub_export_out=""
if ! procsub_export_out="$(cd "$plant" && gp_readout_lib="$exported_helper" TERM=xterm bash <(cat "$setup") --plain 2>&1)"; then
  :
fi
check_exported_helper "process-substituted setup.sh" "$procsub_export_out"
lone_export_out=""
if ! lone_export_out="$(cd "$plant" && gp_readout_lib="$exported_helper" TERM=xterm bash "${lone_dir}/setup.sh" --plain 2>&1)"; then
  :
fi
check_exported_helper "lone setup.sh" "$lone_export_out"

# An inherited PATH with a fake readlink must not steer helper loading.
fakebin="$(mktemp -d)"
cat > "${fakebin}/readlink" <<EOF
#!/bin/sh
printf '%s\n' "${plant}"
EOF
chmod +x "${fakebin}/readlink"
path_export_out=""
if ! path_export_out="$(cd "$plant" && gp_readout_lib="$exported_helper" PATH="${fakebin}:$PATH" TERM=xterm bash "${lone_dir}/setup.sh" --plain 2>&1)"; then
  :
fi
check_exported_helper "lone setup.sh with a planted readlink" "$path_export_out"
rm -rf "$fakebin"
rm -rf "$plant" "$lone_dir"

# Password and settings readout states.
assert_contains "$plain_out" "Admin password: pending" "demo password is pending before the prompt"
settings_dir="$(mktemp -d)"
settings_src="$(awk '/^gp_local_settings_line\(\)/,/^gp_print_validation_lines\(\)/ {if ($0 ~ /^gp_print_validation_lines/) exit; print}' "$setup")"
if [[ -z "$settings_src" ]]; then
  note "FAIL could not extract gp_local_settings_line"
  fail=1
else
  missing_src="${settings_src//\/var\/lib\/guest-portal\/settings.local/${settings_dir}/missing.local}"
  missing_out="$(
    bash -c 'set -euo pipefail; source "$1"; readout_init --plain; eval "$2"; gp_local_settings_line' \
      bash "$readout" "$missing_src"
  )"
  if [[ "$missing_out" != *"[ok] Local settings/defaults: not saved on this host"* ]]; then
    note "FAIL missing settings file: ${missing_out}"
    fail=1
  fi
  printf 'GUEST_PORTAL_DIR=/opt/guest-portal\n' > "${settings_dir}/settings.local"
  present_src="${settings_src//\/var\/lib\/guest-portal\/settings.local/${settings_dir}/settings.local}"
  present_out="$(
    bash -c 'set -euo pipefail; source "$1"; readout_init --plain; eval "$2"; gp_local_settings_line' \
      bash "$readout" "$present_src"
  )"
  if [[ "$present_out" != *"[ok] Local settings/defaults: present"* ]]; then
    note "FAIL present settings file: ${present_out}"
    fail=1
  fi
  ln -s "${settings_dir}/settings.local" "${settings_dir}/settings.link"
  link_src="${settings_src//\/var\/lib\/guest-portal\/settings.local/${settings_dir}/settings.link}"
  link_out="$(
    bash -c 'set -euo pipefail; source "$1"; readout_init --plain; eval "$2"; gp_local_settings_line' \
      bash "$readout" "$link_src"
  )"
  if [[ "$link_out" != *"[fail] Local settings/defaults:"* || "$link_out" != *"symlink"* ]]; then
    note "FAIL symlink settings file: ${link_out}"
    fail=1
  fi
fi
# After the prompt, the installer prints set or not set, never the secret.
after_src="$(grep -n 'Admin password' "$setup" || true)"
if [[ "$after_src" != *"readout_mask_secret"* ]]; then
  note "FAIL setup.sh does not mask the admin password after the prompt"
  fail=1
fi
if ! grep -Fq 'readout_setting "" "Admin password" "pending"' "$setup"; then
  note "FAIL first readout does not show the admin password as pending"
  fail=1
fi
rm -rf "$settings_dir"

# install.sh must abort when a SHA-256 does not match MANIFEST.md.
# Tests use a local directory behind the explicit test flag. Production
# downloads stay on https://raw.githubusercontent.com.
serve="$(mktemp -d)"
mkdir -p "${serve}/scripts/lib"
cp "$setup" "${serve}/setup.sh"
cp "$readout" "${serve}/scripts/lib/readout.sh"
python3 - "$serve" <<'PY'
import hashlib, pathlib, sys
root = pathlib.Path(sys.argv[1])
rows = []
for rel in ("setup.sh", "scripts/lib/readout.sh"):
    data = (root / rel).read_bytes()
    rows.append(f"| `{rel}` | {len(data)} | `{hashlib.sha256(data).hexdigest()}` |")
(root / "MANIFEST.md").write_text(
    "# test manifest\n\n| Path | Bytes | SHA-256 |\n| --- | ---: | --- |\n" + "\n".join(rows) + "\n"
)
PY
printf '\n# tampered\n' >> "${serve}/scripts/lib/readout.sh"
mismatch_rc=0
mismatch_out="$(GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$serve" bash "$install" --plain 2>&1)" || mismatch_rc=$?
if [[ "$mismatch_rc" -eq 0 ]]; then
  note "FAIL checksum mismatch did not abort install.sh"
  fail=1
fi
if [[ "$mismatch_out" != *"SHA-256 does not match MANIFEST.md"* ]]; then
  note "FAIL checksum mismatch message: ${mismatch_out}"
  fail=1
fi
# A planted sha256sum on PATH must not make the tampered helper pass.
fakehash="$(mktemp -d)"
cat > "${fakehash}/sha256sum" <<'EOF'
#!/bin/sh
printf '%s  %s\n' "0000000000000000000000000000000000000000000000000000000000000000" "$1"
EOF
chmod +x "${fakehash}/sha256sum"
planted_rc=0
planted_out="$(PATH="${fakehash}:$PATH" GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$serve" bash "$install" --plain 2>&1)" || planted_rc=$?
if [[ "$planted_rc" -eq 0 || "$planted_out" != *"SHA-256 does not match MANIFEST.md"* ]]; then
  note "FAIL planted sha256sum changed the install.sh hash check: ${planted_out}"
  fail=1
fi
rm -rf "$fakehash"
# Restore the helper, then drop its manifest entry.
cp "$readout" "${serve}/scripts/lib/readout.sh"
python3 - "${serve}/MANIFEST.md" <<'PY'
import pathlib, sys
pathlib.Path(sys.argv[1]).write_text(
    "# test manifest\n\n| Path | Bytes | SHA-256 |\n| --- | ---: | --- |\n| `setup.sh` | 1 | `00` |\n"
)
PY
missing_rc=0
missing_manifest_out="$(GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$serve" bash "$install" --plain 2>&1)" || missing_rc=$?
if [[ "$missing_rc" -eq 0 ]]; then
  note "FAIL missing MANIFEST entry did not abort install.sh"
  fail=1
fi
if [[ "$missing_manifest_out" != *"does not match MANIFEST.md"* && "$missing_manifest_out" != *"missing from MANIFEST.md"* ]]; then
  note "FAIL missing MANIFEST entry message: ${missing_manifest_out}"
  fail=1
fi
rm -rf "$serve"

# RAW_BASE override is refused unless the test flag is set, and even then
# only https://raw.githubusercontent.com is accepted. --branch cannot combine.
override_rc=0
override_out="$(GUEST_PORTAL_RAW_BASE="http://192.0.2.10/guest-portal" bash "$install" --plain 2>&1)" || override_rc=$?
if [[ "$override_rc" -eq 0 || "$override_out" != *"Refusing GUEST_PORTAL_RAW_BASE"* ]]; then
  note "FAIL HTTP RAW_BASE override was not refused: ${override_out}"
  fail=1
fi
https_rc=0
https_out="$(GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_RAW_BASE="https://example.com/guest-portal" bash "$install" --plain 2>&1)" || https_rc=$?
if [[ "$https_rc" -eq 0 || "$https_out" != *"only https://raw.githubusercontent.com is allowed"* ]]; then
  note "FAIL non-allowlisted HTTPS override was not refused: ${https_out}"
  fail=1
fi
branch_rc=0
branch_out="$(GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_RAW_BASE="https://raw.githubusercontent.com/bon1wheel636/guest-portal/main" bash "$install" --branch main --plain 2>&1)" || branch_rc=$?
if [[ "$branch_rc" -eq 0 || "$branch_out" != *"cannot be used together"* && "$branch_out" != *"together with --branch"* ]]; then
  note "FAIL --branch combined with RAW_BASE was not refused: ${branch_out}"
  fail=1
fi

# ERR trap from setup.sh must keep the original exit status.
trap_src="$(awk '/^gp_readout_on_err\(\)/,/^gp_commit_pair\(\)/ {if ($0 ~ /^gp_commit_pair/) exit; print}' "$setup")"
if [[ -z "$trap_src" ]]; then
  note "FAIL could not extract setup.sh traps"
  fail=1
else
  err_rc=0
  bash -c 'set -euo pipefail; source "$1"; readout_init --plain; eval "$2"; trap "gp_readout_on_err \$?" ERR; trap gp_readout_on_int INT; bash -c "exit 42"' \
    bash "$readout" "$trap_src" >/dev/null 2>&1 || err_rc=$?
  if [[ "$err_rc" -ne 42 ]]; then
    note "FAIL ERR trap exit status: ${err_rc}"
    fail=1
  fi

  int_rc=0
  # Background jobs ignore SIGINT unless job control is on.
  set -m
  bash -c 'set -euo pipefail; source "$1"; readout_init --plain; eval "$2"; trap "gp_readout_on_err \$?" ERR; trap gp_readout_on_int INT; sleep 30' \
    bash "$readout" "$trap_src" >/dev/null 2>&1 &
  int_pid=$!
  sleep 0.3
  kill -INT "$int_pid" 2>/dev/null || true
  wait "$int_pid" || int_rc=$?
  set +m
  if [[ "$int_rc" -ne 130 ]]; then
    note "FAIL INT trap exit status: ${int_rc}"
    fail=1
  fi
fi

# Control characters in a printed value must not reach the terminal.
esc_line="$(readout_setting "" "Hostname" $'guest\033portal')"
assert_contains "$esc_line" "Hostname: guestportal" "ESC byte is stripped from a setting"
assert_absent "$esc_line" $'\033' "setting line has no ESC byte"
banner_override="$(READOUT_BANNER_ART='PLANTED_BANNER_ART' bash "$readout" --plain)"
assert_absent "$banner_override" "PLANTED_BANNER_ART" "inherited READOUT_BANNER_ART is ignored"
assert_contains "$banner_override" "____                 _     ____" "built-in banner art is still printed"

# GIT_DIR must not redirect the checkout SHA.
fake_git="$(mktemp -d)"
git -C "$fake_git" init -q
git -C "$fake_git" -c user.email=dev@example.com -c user.name=dev commit -q --allow-empty -m placeholder
fake_sha="$(git -C "$fake_git" rev-parse HEAD)"
real_sha="$(git -C "$root" rev-parse HEAD)"
git_dir_line="$(GIT_DIR="${fake_git}/.git" GIT_WORK_TREE="$fake_git" readout_git_sha "$root")"
assert_contains "$git_dir_line" "$real_sha" "GIT_DIR does not replace the checkout SHA"
assert_absent "$git_dir_line" "$fake_sha" "GIT_DIR fake SHA is ignored"
rm -rf "$fake_git"

# Helper path checks on a copied checkout. Placeholders only.
copy_checkout() {
  local dest="$1"
  mkdir -p "${dest}/scripts/lib"
  cp "$setup" "${dest}/setup.sh"
  cp "$readout" "${dest}/scripts/lib/readout.sh"
  cp "${root}/MANIFEST.md" "${dest}/MANIFEST.md"
  chmod 755 "${dest}/setup.sh" "${dest}/scripts" "${dest}/scripts/lib"
  chmod 644 "${dest}/scripts/lib/readout.sh" "${dest}/MANIFEST.md"
}
refuse_helper() {
  local label="$1"
  local dir="$2"
  local out=""
  out="$(TERM=xterm bash "${dir}/setup.sh" --plain 2>&1 || true)"
  if [[ "$out" == *"PLANTED_READOUT_HELPER"* || "$out" == *"Guest Portal"* && "$out" != *"Missing scripts/lib/readout.sh"* && "$out" != *"does not match MANIFEST.md"* ]]; then
    note "FAIL ${label}: ${out}"
    fail=1
  fi
}

sym_dir="$(mktemp -d)"
copy_checkout "$sym_dir"
rm -rf "${sym_dir}/scripts/lib"
mkdir -p "${sym_dir}/planted"
cat > "${sym_dir}/planted/readout.sh" <<'EOF'
printf 'PLANTED_READOUT_HELPER\n'
readout_init() { :; }
EOF
ln -s "${sym_dir}/planted" "${sym_dir}/scripts/lib"
refuse_helper "symlinked scripts/lib" "$sym_dir"
rm -rf "$sym_dir"

ww_dir="$(mktemp -d)"
copy_checkout "$ww_dir"
chmod 666 "${ww_dir}/scripts/lib/readout.sh"
refuse_helper "world-writable readout.sh" "$ww_dir"
rm -rf "$ww_dir"

gw_dir="$(mktemp -d)"
copy_checkout "$gw_dir"
chmod 775 "${gw_dir}/scripts"
refuse_helper "group-writable scripts directory" "$gw_dir"
rm -rf "$gw_dir"

# BASH_ENV and an exported function must not survive into helper loading.
env_dir="$(mktemp -d)"
copy_checkout "$env_dir"
cat > "${env_dir}/bash_env" <<'EOF'
source() { printf 'PLANTED_SOURCE_FUNCTION\n'; }
command() { printf 'PLANTED_COMMAND_FUNCTION\n'; }
EOF
bash_env_out="$(BASH_ENV="${env_dir}/bash_env" TERM=xterm bash "${env_dir}/setup.sh" --plain 2>&1 || true)"
if [[ "$bash_env_out" == *"PLANTED_SOURCE_FUNCTION"* || "$bash_env_out" == *"PLANTED_COMMAND_FUNCTION"* ]]; then
  note "FAIL BASH_ENV function override survived startup"
  fail=1
fi
exported_fn_out="$(
  # shellcheck disable=SC2317
  source() { printf 'PLANTED_SOURCE_FUNCTION\n'; }
  export -f source
  TERM=xterm bash "${env_dir}/setup.sh" --plain 2>&1 || true
)"
if [[ "$exported_fn_out" == *"PLANTED_SOURCE_FUNCTION"* ]]; then
  note "FAIL exported source function survived startup"
  fail=1
fi
rm -rf "$env_dir"

# Secrets must not appear on a bash -x trace when masking is wrapped the
# same way setup.sh wraps secret reads.
trace_out="$(bash -x -c 'source "$1"; set +x; readout_mask_secret "trace-secret-value"' bash "$readout" 2>&1)"
assert_absent "$trace_out" "trace-secret-value" "bash -x does not print the masked secret"
if ! grep -q 'gp_xtrace_off' "$setup"; then
  note "FAIL setup.sh does not turn off bash -x around secrets"
  fail=1
fi
if ! grep -q 'readout_sanitize' "$setup"; then
  note "FAIL setup.sh completion path does not sanitize the hostname"
  fail=1
fi
# shellcheck disable=SC2016
if grep -q 'PASS_B64=$ADMIN_PASS_B64' "$setup" || grep -q 'SMB_P_B64=$SMB_PASS_B64' "$setup"; then
  note "FAIL setup.sh still puts a base64 secret on the pct exec argument list"
  fail=1
fi
if ! grep -q 'umask 077' "$install"; then
  note "FAIL install.sh does not set umask 077"
  fail=1
fi

# Round 2: UTF-8 sanitizing, printf completion, xtrace, temp cleanup, proxies, docs.
utf_line="$(readout_setting "" "Hostname" $'guest\033portal')"
assert_contains "$utf_line" "Hostname: guestportal" "ESC byte is stripped"
c1_line="$(readout_setting "" "Hostname" $'guest\302\205portal')"
assert_contains "$c1_line" "Hostname: guestportal" "UTF-8 C1 sequence is stripped"
assert_absent "$c1_line" $'\302\205' "UTF-8 C1 sequence is absent"
agrave_line="$(readout_setting "" "Hostname" "guestÀportal")"
assert_contains "$agrave_line" "Hostname: guestÀportal" "hostname keeps À"

if grep -n 'echo -e .*CT_HOSTNAME' "$setup" >/dev/null; then
  note "FAIL completion line still prints the hostname with echo -e"
  fail=1
fi
if ! grep -Fq "printf '%s' \"\$(readout_sanitize \"\${CT_HOSTNAME}\")\"" "$setup"; then
  note "FAIL completion line does not print the hostname with printf"
  fail=1
fi
typed_echo="$(echo -e 'guest\033portal')"
typed_printf="$(printf '%s\n' 'guest\033portal')"
if [[ "$typed_echo" == *$'\033'* ]]; then
  :
else
  note "FAIL echo -e did not expand a typed escape, test assumption is wrong"
  fail=1
fi
assert_absent "$typed_printf" $'\033' "printf keeps a typed backslash-033 literal"
assert_contains "$typed_printf" 'guest\033portal' "printf prints the typed hostname text"

# shellcheck disable=SC2016
compare_line="$(grep -n 'ADMIN_PASS" == "$ADMIN_PASS_CONFIRM"' "$setup" | head -n 1 | cut -d: -f1 || true)"
admin_off_line="$(grep -n 'gp_read_reply ADMIN_PASS 1 "  Admin password: "' "$setup" | head -n 1 | cut -d: -f1 || true)"
restore_before_compare="$(awk -v start="$admin_off_line" -v stop="$compare_line" 'NR>start && NR<stop && /gp_xtrace_restore/ {print NR; exit}' "$setup")"
success_unset="$(grep -n '^  unset ADMIN_PASS$' "$setup" | head -n 1 | cut -d: -f1 || true)"
restore_before_unset="$(awk -v start="$compare_line" -v stop="$success_unset" 'NR>start && NR<stop && /gp_xtrace_restore/ && prev !~ /unset ADMIN_PASS ADMIN_PASS_CONFIRM/ {print NR; exit} {prev=$0}' "$setup")"
if [[ -z "$compare_line" || -z "$admin_off_line" || -n "$restore_before_compare" || -z "$success_unset" || -n "$restore_before_unset" || "$success_unset" -lt "$compare_line" ]]; then
  note "FAIL admin password compare is not covered by xtrace off"
  fail=1
fi
smb_read_line="$(grep -n 'gp_read_reply smb_pass 1 "  SMB password: "' "$setup" | head -n 1 | cut -d: -f1 || true)"
smb_unset_line="$(grep -n 'unset smb_pass' "$setup" | head -n 1 | cut -d: -f1 || true)"
smb_restore_early="$(awk -v start="$smb_read_line" -v stop="$smb_unset_line" 'NR>start && NR<stop && /gp_xtrace_restore/ {print NR; exit}' "$setup")"
if [[ -z "$smb_read_line" || -z "$smb_unset_line" || -n "$smb_restore_early" || "$smb_unset_line" -lt "$smb_read_line" ]]; then
  note "FAIL SMB password use is not covered by xtrace off"
  fail=1
fi
trace_compare="$(bash -x -c 'set +x; ADMIN_PASS=trace-secret-value; ADMIN_PASS_CONFIRM=trace-secret-value; [[ "$ADMIN_PASS" == "$ADMIN_PASS_CONFIRM" ]]; unset ADMIN_PASS ADMIN_PASS_CONFIRM' 2>&1)"
assert_absent "$trace_compare" "trace-secret-value" "bash -x stays off through the password compare"

if ! grep -q 'trap .*gp-smb' "$setup" && ! grep -q 'gp-smb' "$setup"; then
  note "FAIL SMB temp file path is missing"
  fail=1
fi
if grep -A2 'gp-smb' "$setup" | grep -q 'rm -f .* &&'; then
  note "FAIL SMB temp file is removed only on the success chain"
  fail=1
fi
smb_tmp_dir="$(mktemp -d)"
smb_tmp="${smb_tmp_dir}/gp-smb.test"
# Same cleanup shape as the SMB step: remove the temp file even when the step fails.
bash -c 'tmp="$1"; trap '\''rm -f "$tmp"'\'' EXIT; printf secret > "$tmp"; exit 7' bash "$smb_tmp" || true
if [[ -e "$smb_tmp" ]]; then
  note "FAIL SMB-style trap left the temp file after a failed step"
  fail=1
fi
rm -rf "$smb_tmp_dir"

proxy_dir="$(mktemp -d)"
copy_checkout "$proxy_dir"
proxy_log="${proxy_dir}/proxy.log"
python3 - "$proxy_log" <<'PY' &
import socket, sys, threading
log = sys.argv[1]
srv = socket.socket()
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("127.0.0.1", 0))
srv.listen(5)
open(log + ".port", "w").write(str(srv.getsockname()[1]))
srv.settimeout(8)
try:
    while True:
        conn, _ = srv.accept()
        data = conn.recv(4096)
        open(log, "ab").write(data)
        conn.close()
except Exception:
    pass
PY
proxy_pid=$!
for _ in $(seq 1 30); do
  [[ -f "${proxy_log}.port" ]] && break
  sleep 0.1
done
proxy_port="$(cat "${proxy_log}.port")"
HTTPS_PROXY="http://127.0.0.1:${proxy_port}" timeout 3 bash "$install" --plain >/dev/null 2>&1 || true
if [[ ! -s "$proxy_log" ]]; then
  note "FAIL HTTPS_PROXY was not kept across the install.sh re-exec"
  fail=1
fi
for proxy_script in "$install" "$setup"; do
  for proxy_name in HTTPS_PROXY HTTP_PROXY NO_PROXY https_proxy http_proxy no_proxy; do
    if ! grep -q "$proxy_name" "$proxy_script"; then
      note "FAIL ${proxy_script} does not keep ${proxy_name}"
      fail=1
    fi
  done
  proxy_re="$(sed -n "s/^[[:space:]]*_gp_proxy_re='\\(.*\\)'$/\\1/p" "$proxy_script" | head -n 1)"
  if [[ -z "$proxy_re" ]]; then
    note "FAIL ${proxy_script} has no proxy allowlist"
    fail=1
  else
    if [[ ! "http://127.0.0.1:${proxy_port}" =~ $proxy_re ]]; then
      note "FAIL ${proxy_script} proxy allowlist rejects a plain proxy URL"
      fail=1
    fi
    if [[ "http://127.0.0.1:${proxy_port}\$x" =~ $proxy_re ]]; then
      note "FAIL ${proxy_script} proxy allowlist accepts a value containing \$"
      fail=1
    fi
    if [[ "http://127.0.0.1:${proxy_port};id" =~ $proxy_re ]]; then
      note "FAIL ${proxy_script} proxy allowlist accepts a value containing ;"
      fail=1
    fi
  fi
done
kill "$proxy_pid" 2>/dev/null || true
wait "$proxy_pid" 2>/dev/null || true
rm -rf "$proxy_dir"

readme="${root}/README.md"
if ! grep -Fq 'env -i bash /root/guest-portal-install.sh' "$readme"; then
  note "FAIL README does not recommend env -i bash install.sh"
  fail=1
fi
# shellcheck disable=SC2016
if ! grep -Fq 'bash -c "$(curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/main/install.sh)"' "$readme"; then
  note "FAIL README dropped the one-liner form"
  fail=1
fi
# shellcheck disable=SC2016
if ! grep -Fq 'inherits `BASH_ENV`' "$readme"; then
  note "FAIL README does not note that the one-liner inherits BASH_ENV"
  fail=1
fi
if grep -n 'install.sh \\$' "$readme" >/dev/null; then
  note "FAIL README install command uses a backslash continuation"
  fail=1
fi
for note_text in \
  "Reduced environment: rerun from a clean root shell" \
  "Helper re-hash: restore" \
  "Group-writable helper path: run \`chmod go-w\`" \
  "MANIFEST mismatch: restore the checkout files"; do
  if ! grep -Fq "$note_text" "$readme"; then
    note "FAIL README upgrade note missing: ${note_text}"
    fail=1
  fi
done
if ! grep -Fq "chmod go-w" "${root}/CHANGELOG.md"; then
  note "FAIL CHANGELOG upgrade note does not say how to fix a group-writable helper"
  fail=1
fi

deploy="${root}/DEPLOY.md"
if ! grep -Fq 'env -i bash /root/guest-portal-install.sh' "$deploy"; then
  note "FAIL DEPLOY.md does not recommend env -i bash install.sh"
  fail=1
fi
# shellcheck disable=SC2016
if ! grep -Fq 'inherits `BASH_ENV`' "$deploy"; then
  note "FAIL DEPLOY.md does not note that the one-liner inherits BASH_ENV"
  fail=1
fi
if ! grep -Fq 'set the proxy variables' "$deploy" && ! grep -Fq 'proxy variables set' "$deploy"; then
  note "FAIL DEPLOY.md does not say to set proxy variables again"
  fail=1
fi
if grep -n 'install.sh \\$' "$deploy" >/dev/null; then
  note "FAIL DEPLOY.md install command uses a backslash continuation"
  fail=1
fi
for note_text in \
  "Reduced environment: rerun from a clean root shell" \
  "Helper re-hash: restore" \
  "Group-writable helper path: run \`chmod go-w\`" \
  "MANIFEST mismatch: restore the checkout files"; do
  if ! grep -Fq "$note_text" "$deploy"; then
    note "FAIL DEPLOY.md upgrade note missing: ${note_text}"
    fail=1
  fi
done

# bash -c has no script file, so install.sh must re-exec a temp copy under env -i.
# A readonly BASH_ENV function must not survive into the checksum check.
cserve="$(mktemp -d)"
mkdir -p "${cserve}/scripts/lib"
cp "$setup" "${cserve}/setup.sh"
cp "$readout" "${cserve}/scripts/lib/readout.sh"
python3 - "$cserve" <<'PY'
import hashlib, pathlib, sys
root = pathlib.Path(sys.argv[1])
rows = []
for rel in ("setup.sh", "scripts/lib/readout.sh"):
    data = (root / rel).read_bytes()
    rows.append(f"| `{rel}` | {len(data)} | `{hashlib.sha256(data).hexdigest()}` |")
(root / "MANIFEST.md").write_text(
    "# test manifest\n\n| Path | Bytes | SHA-256 |\n| --- | ---: | --- |\n" + "\n".join(rows) + "\n"
)
PY
printf '\n# tampered\n' >> "${cserve}/scripts/lib/readout.sh"
cbash_env="$(mktemp)"
cat > "$cbash_env" <<'EOF'
verify_download() { printf 'PLANTED_VERIFY\n'; return 0; }
readonly -f verify_download
EOF
cbash_rc=0
# shellcheck disable=SC2016
cbash_out="$(BASH_ENV="$cbash_env" GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$cserve" bash -c "$(cat "$install")" --plain 2>&1)" || cbash_rc=$?
if [[ "$cbash_rc" -eq 0 || "$cbash_out" == *"PLANTED_VERIFY"* || "$cbash_out" != *"SHA-256 does not match MANIFEST.md"* ]]; then
  note "FAIL bash -c install.sh did not re-exec past BASH_ENV: ${cbash_out}"
  fail=1
fi
# An inherited clean marker must not skip that re-exec.
marker_rc=0
marker_out="$(GP_INSTALLER_CLEAN=1 BASH_ENV="$cbash_env" GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$cserve" bash -c "$(cat "$install")" --plain 2>&1)" || marker_rc=$?
if [[ "$marker_rc" -eq 0 || "$marker_out" == *"PLANTED_VERIFY"* || "$marker_out" != *"SHA-256 does not match MANIFEST.md"* ]]; then
  note "FAIL inherited GP_INSTALLER_CLEAN skipped the bash -c re-exec: ${marker_out}"
  fail=1
fi
file_marker_rc=0
file_marker_out="$(GP_INSTALLER_CLEAN=1 BASH_ENV="$cbash_env" GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$cserve" bash "$install" --plain 2>&1)" || file_marker_rc=$?
if [[ "$file_marker_rc" -eq 0 || "$file_marker_out" == *"PLANTED_VERIFY"* || "$file_marker_out" != *"SHA-256 does not match MANIFEST.md"* ]]; then
  note "FAIL inherited GP_INSTALLER_CLEAN skipped the install.sh re-exec: ${file_marker_out}"
  fail=1
fi
# An inherited copy path must not delete a file outside the installer's temp dir.
outside_copy="$(mktemp)"
printf 'keep-me\n' > "$outside_copy"
GP_INSTALLER_CLEAN=1 GP_INSTALL_COPY="$outside_copy" GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$cserve" bash "$install" --plain >/dev/null 2>&1 || true
GP_INSTALL_COPY="$outside_copy" GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$cserve" bash -c "$(cat "$install")" --plain >/dev/null 2>&1 || true
if [[ ! -f "$outside_copy" ]] || ! grep -qx 'keep-me' "$outside_copy"; then
  note "FAIL inherited GP_INSTALL_COPY deleted an outside file"
  fail=1
fi
# A symlink copy must leave both the link and its target in place.
symlink_target="$(mktemp)"
symlink_copy="$(mktemp -u)"
printf 'keep-link\n' > "$symlink_target"
ln -s "$symlink_target" "$symlink_copy"
GP_INSTALL_COPY="$symlink_copy" GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$cserve" bash "$install" --plain >/dev/null 2>&1 || true
if [[ ! -L "$symlink_copy" || ! -f "$symlink_target" ]] || ! grep -qx 'keep-link' "$symlink_target"; then
  note "FAIL inherited GP_INSTALL_COPY symlink or its target was deleted"
  fail=1
fi
rm -f "$symlink_copy" "$symlink_target"
# A hard link to an outside file must leave that file unchanged.
hard_target="$(mktemp)"
hard_copy="$(mktemp -u)"
printf 'keep-hard\n' > "$hard_target"
ln "$hard_target" "$hard_copy"
GP_INSTALL_COPY="$hard_copy" GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$cserve" bash "$install" --plain >/dev/null 2>&1 || true
if [[ ! -f "$hard_target" || ! -f "$hard_copy" ]] || ! grep -qx 'keep-hard' "$hard_target"; then
  note "FAIL inherited GP_INSTALL_COPY hard link changed the outside file"
  fail=1
fi
rm -f "$hard_copy" "$hard_target"
# A crafted, well-formed caller directory must survive, and each inherited
# marker must still force the clean re-exec.
caller_dir="$(mktemp -d /tmp/guest-portal-install.XXXXXXXX)"
chmod 700 "$caller_dir"
printf '%s\n' 0123456789abcdef0123456789abcdef > "${caller_dir}/nonce"
chmod 600 "${caller_dir}/nonce"
printf 'caller-copy\n' > "${caller_dir}/install.sh"
chmod 700 "${caller_dir}/install.sh"
for marker in GP_INSTALL_DIR GP_INSTALL_COPY GP_INSTALLER_CLEAN GP_INSTALL_NONCE; do
  marker_rc=0
  marker_out="$(
    env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME="${HOME:-/tmp}" TERM=dumb LANG=C.UTF-8 USER="$(id -un)" \
      GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$cserve" BASH_ENV="$cbash_env" \
      "${marker}=caller" GP_INSTALL_DIR="$caller_dir" \
      GP_INSTALL_COPY="${caller_dir}/install.sh" bash "$install" --plain 2>&1
  )" || marker_rc=$?
  if [[ "$marker_rc" -eq 0 || "$marker_out" == *"PLANTED_VERIFY"* || "$marker_out" != *"SHA-256 does not match MANIFEST.md"* ]]; then
    note "FAIL inherited ${marker} skipped the install.sh re-exec: ${marker_out}"
    fail=1
  fi
  if [[ ! -d "$caller_dir" || ! -f "${caller_dir}/nonce" || ! -f "${caller_dir}/install.sh" ]]; then
    note "FAIL inherited ${marker} removed a caller-created install directory"
    fail=1
  fi
done
rm -rf "$caller_dir"
# The normal bash -c path reaches the checksum check without BASH_ENV.
plain_c_rc=0
plain_c_out="$(GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$cserve" bash -c "$(cat "$install")" --plain 2>&1)" || plain_c_rc=$?
if [[ "$plain_c_rc" -eq 0 || "$plain_c_out" != *"SHA-256 does not match MANIFEST.md"* ]]; then
  note "FAIL normal bash -c install.sh did not reach the checksum check: ${plain_c_out}"
  fail=1
fi
# The parent removes its bash -c temp directory after success, failure, and SIGINT.
ok_serve="$(mktemp -d)"
mkdir -p "${ok_serve}/scripts/lib"
printf '#!/bin/bash\nexit 0\n' > "${ok_serve}/setup.sh"
cp "$readout" "${ok_serve}/scripts/lib/readout.sh"
python3 - "$ok_serve" <<'PY'
import hashlib, pathlib, sys
root = pathlib.Path(sys.argv[1])
rows = []
for rel in ("setup.sh", "scripts/lib/readout.sh"):
    data = (root / rel).read_bytes()
    rows.append(f"| `{rel}` | {len(data)} | `{hashlib.sha256(data).hexdigest()}` |")
(root / "MANIFEST.md").write_text(
    "# test manifest\n\n| Path | Bytes | SHA-256 |\n| --- | ---: | --- |\n" + "\n".join(rows) + "\n"
)
PY
install_dirs() {
  find /tmp -maxdepth 1 -type d -name 'guest-portal-install.*' -user "$(id -un)" | sort
}
before_dirs="$(install_dirs)"
ok_rc=0
GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$ok_serve" bash -c "$(cat "$install")" --plain >/dev/null 2>&1 || ok_rc=$?
if [[ "$ok_rc" -ne 0 ]]; then
  note "FAIL successful bash -c install.sh exited ${ok_rc}"
  fail=1
fi
if [[ "$(install_dirs)" != "$before_dirs" ]]; then
  note "FAIL parent temp directory remained after a successful install"
  fail=1
fi
GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$cserve" bash -c "$(cat "$install")" --plain >/dev/null 2>&1 || true
if [[ "$(install_dirs)" != "$before_dirs" ]]; then
  note "FAIL parent temp directory remained after a failed install"
  fail=1
fi
sleep_serve="$(mktemp -d)"
mkdir -p "${sleep_serve}/scripts/lib"
printf '#!/bin/bash\nsleep 30\n' > "${sleep_serve}/setup.sh"
cp "$readout" "${sleep_serve}/scripts/lib/readout.sh"
python3 - "$sleep_serve" <<'PY'
import hashlib, pathlib, sys
root = pathlib.Path(sys.argv[1])
rows = []
for rel in ("setup.sh", "scripts/lib/readout.sh"):
    data = (root / rel).read_bytes()
    rows.append(f"| `{rel}` | {len(data)} | `{hashlib.sha256(data).hexdigest()}` |")
(root / "MANIFEST.md").write_text(
    "# test manifest\n\n| Path | Bytes | SHA-256 |\n| --- | ---: | --- |\n" + "\n".join(rows) + "\n"
)
PY
# A terminal delivers SIGINT to the foreground process group.
set -m
GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$sleep_serve" bash -c "$(cat "$install")" --plain >/dev/null 2>&1 &
sleep_pid=$!
seen_dir=0
for _ in $(seq 1 50); do
  if [[ "$(install_dirs)" != "$before_dirs" ]]; then
    seen_dir=1
    break
  fi
  sleep 0.1
done
kill -INT -- "-${sleep_pid}" 2>/dev/null || true
sleep_rc=0
wait "$sleep_pid" || sleep_rc=$?
set +m
if [[ "$seen_dir" -ne 1 ]]; then
  note "FAIL bash -c install did not create a parent temp directory before SIGINT"
  fail=1
fi
if [[ "$sleep_rc" -ne 130 ]]; then
  note "FAIL SIGINT did not exit 130: ${sleep_rc}"
  fail=1
fi
if [[ "$(install_dirs)" != "$before_dirs" ]]; then
  note "FAIL parent temp directory remained after SIGINT"
  fail=1
fi
rm -rf "$ok_serve" "$sleep_serve"
# Piped answers must survive the clean re-exec.
answer_serve="$(mktemp -d)"
mkdir -p "${answer_serve}/scripts/lib"
cat > "${answer_serve}/setup.sh" <<'EOF'
#!/bin/bash
IFS= read -r line || exit 1
printf 'GOT_ANSWER:%s\n' "$line"
EOF
cp "$readout" "${answer_serve}/scripts/lib/readout.sh"
python3 - "$answer_serve" <<'PY'
import hashlib, pathlib, sys
root = pathlib.Path(sys.argv[1])
rows = []
for rel in ("setup.sh", "scripts/lib/readout.sh"):
    data = (root / rel).read_bytes()
    rows.append(f"| `{rel}` | {len(data)} | `{hashlib.sha256(data).hexdigest()}` |")
(root / "MANIFEST.md").write_text(
    "# test manifest\n\n| Path | Bytes | SHA-256 |\n| --- | ---: | --- |\n" + "\n".join(rows) + "\n"
)
PY
check_piped_answer() {
  local label="$1"
  shift
  local out=""
  out="$(printf 'piped-answer\n' | "$@" env GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$answer_serve" bash "$install" --plain 2>&1)" || true
  if [[ "$out" != *"GOT_ANSWER:piped-answer"* ]]; then
    note "FAIL piped answer did not survive ${label}: ${out}"
    fail=1
  fi
}
check_piped_answer "a normal re-exec"
check_piped_answer "BASH_ENV" env BASH_ENV="$cbash_env"
check_piped_answer "ENV" env ENV="$cbash_env"
exported_answer=""
exported_answer="$(
  printf 'piped-answer\n' | {
    # shellcheck disable=SC2317
    exported_marker() { :; }
    export -f exported_marker
    GUEST_PORTAL_INSTALL_TEST=1 GUEST_PORTAL_TEST_DIR="$answer_serve" bash "$install" --plain
  } 2>&1
)" || true
if [[ "$exported_answer" != *"GOT_ANSWER:piped-answer"* ]]; then
  note "FAIL piped answer did not survive an exported function: ${exported_answer}"
  fail=1
fi
rm -rf "$answer_serve"
# curl | bash, simulated under a pty, must finish and must not execute typed text.
pipe_out="$(
  INSTALL="$install" CSERVE="$cserve" timeout 20 python3 - <<'PY'
import os, pty, select, signal, sys, time
deadline = time.time() + 15
pid, fd = pty.fork()
if pid == 0:
    os.environ["GUEST_PORTAL_INSTALL_TEST"] = "1"
    os.environ["GUEST_PORTAL_TEST_DIR"] = os.environ["CSERVE"]
    os.execvp("bash", ["bash", "-c", 'cat "$INSTALL" | bash -s -- --plain'])
chunks = []
sent = False
while time.time() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.3)
    if ready:
        try:
            data = os.read(fd, 1024)
        except OSError:
            break
        if not data:
            break
        chunks.append(data)
    text = b"".join(chunks)
    if not sent and b"SHA-256 does not match MANIFEST.md" in text:
        os.write(fd, b"echo INJECTED_OUTPUT\n")
        sent = True
    waited, _status = os.waitpid(pid, os.WNOHANG)
    if waited == pid:
        break
else:
    os.kill(pid, signal.SIGKILL)
    os.waitpid(pid, 0)
    sys.stderr.write("curl pipe install timed out\n")
    sys.exit(1)
sys.stdout.buffer.write(b"".join(chunks))
PY
)" || pipe_rc=$?
pipe_rc=${pipe_rc:-0}
if [[ "$pipe_out" != *"SHA-256 does not match MANIFEST.md"* ]]; then
  note "FAIL curl | bash did not reach setup: ${pipe_out}"
  fail=1
fi
if printf '%s\n' "$pipe_out" | grep -qx 'INJECTED_OUTPUT'; then
  note "FAIL typed terminal text was executed as shell: ${pipe_out}"
  fail=1
fi
# No controlling terminal: prompts warn and take the non-interactive path.
notty_out=""
notty_rc=0
notty_out="$(
  # shellcheck disable=SC2016
  SETUP="$setup" timeout 15 setsid -w bash -c '
    eval "$(sed -n "/^gp_tty_can_open()/,/^}/p" "$SETUP")"
    eval "$(sed -n "/^gp_read_reply()/,/^}/p" "$SETUP")"
    gp_read_reply answer 0 "Answer: "
  ' </dev/null 2>&1
)" || notty_rc=$?
if [[ "$notty_rc" -eq 124 ]]; then
  note "FAIL setup.sh hung when no terminal was available"
  fail=1
fi
if [[ "$notty_rc" -eq 0 || "$notty_out" != *"No terminal is available for prompts"* ]]; then
  note "FAIL setup.sh did not fall back when no terminal was available: ${notty_out}"
  fail=1
fi
rm -f "$outside_copy" "$cbash_env"
rm -rf "$cserve"

if [[ "$fail" -ne 0 ]]; then
  note "readout tests failed"
  exit 1
fi
printf 'readout tests passed\n'
