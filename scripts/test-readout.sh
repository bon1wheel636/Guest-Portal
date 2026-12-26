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
if ! grep -q 'GP_TARBALL_SHA256=' "$install"; then
  note "FAIL install.sh does not pin the release tarball SHA-256"
  fail=1
fi
if grep -Eq '^main\(\)|main "\$@"' "$install"; then
  note "FAIL install.sh still defines or calls main"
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

# install.sh must abort on a tarball checksum mismatch before extracting.
# Tests use a local fixture tarball behind the explicit test flag.
make_fixture_tarball() {
  local dest_tar="$1"
  local setup_src="$2"
  local stage
  stage="$(mktemp -d)"
  mkdir -p "${stage}/guest-portal-v1.5.0"
  cp "$setup_src" "${stage}/guest-portal-v1.5.0/setup.sh"
  chmod 755 "${stage}/guest-portal-v1.5.0/setup.sh"
  tar -C "$stage" -czf "$dest_tar" guest-portal-v1.5.0
  rm -rf "$stage"
}
fixture_setup="$(mktemp)"
cat > "$fixture_setup" <<'EOF'
#!/usr/bin/env bash
printf 'EXTRACTED_AND_RAN\n'
EOF
fixture_tar="$(mktemp)"
make_fixture_tarball "$fixture_tar" "$fixture_setup"
fixture_hash="$(sha256sum -- "$fixture_tar")"
fixture_hash="${fixture_hash%% *}"
mismatch_rc=0
mismatch_out="$(GUEST_PORTAL_INSTALL_TEST=1 GP_INSTALL_TARBALL="$fixture_tar" GP_INSTALL_TARBALL_SHA256="0000000000000000000000000000000000000000000000000000000000000000" bash "$install" --plain 2>&1)" || mismatch_rc=$?
if [[ "$mismatch_rc" -eq 0 ]]; then
  note "FAIL checksum mismatch did not abort install.sh"
  fail=1
fi
if [[ "$mismatch_out" != *"SHA-256 does not match the pinned hash"* ]]; then
  note "FAIL checksum mismatch message: ${mismatch_out}"
  fail=1
fi
if [[ "$mismatch_out" == *"EXTRACTED_AND_RAN"* ]]; then
  note "FAIL checksum mismatch extracted and ran setup.sh"
  fail=1
fi
# A planted sha256sum on PATH must not make the wrong tarball pass.
fakehash="$(mktemp -d)"
cat > "${fakehash}/sha256sum" <<'EOF'
#!/bin/sh
printf '%s  %s\n' "0000000000000000000000000000000000000000000000000000000000000000" "$1"
EOF
chmod +x "${fakehash}/sha256sum"
planted_rc=0
planted_out="$(PATH="${fakehash}:$PATH" GUEST_PORTAL_INSTALL_TEST=1 GP_INSTALL_TARBALL="$fixture_tar" GP_INSTALL_TARBALL_SHA256="0000000000000000000000000000000000000000000000000000000000000000" bash "$install" --plain 2>&1)" || planted_rc=$?
if [[ "$planted_rc" -eq 0 || "$planted_out" != *"SHA-256 does not match the pinned hash"* || "$planted_out" == *"EXTRACTED_AND_RAN"* ]]; then
  note "FAIL planted sha256sum changed the install.sh hash check: ${planted_out}"
  fail=1
fi
rm -rf "$fakehash"
# A fixture path without the test flag is refused.
override_rc=0
override_out="$(GP_INSTALL_TARBALL="$fixture_tar" GP_INSTALL_TARBALL_SHA256="$fixture_hash" bash "$install" --plain 2>&1)" || override_rc=$?
if [[ "$override_rc" -eq 0 || "$override_out" != *"Refusing GP_INSTALL_TARBALL"* ]]; then
  note "FAIL test tarball override was accepted without the test flag: ${override_out}"
  fail=1
fi
rm -f "$fixture_setup" "$fixture_tar"
# An exact ".." member must be refused before extract.
dot_setup="$(mktemp)"
cat > "$dot_setup" <<'EOF'
#!/usr/bin/env bash
printf 'DOTDOT_RAN\n'
EOF
dot_tar="$(mktemp)"
DOT_SETUP="$dot_setup" DOT_TAR="$dot_tar" python3 - <<'PY'
import os, tarfile
setup = os.environ["DOT_SETUP"]
dest = os.environ["DOT_TAR"]
with tarfile.open(dest, "w:gz") as archive:
    archive.add(setup, arcname="guest-portal-v1.5.0/setup.sh")
    info = tarfile.TarInfo("..")
    info.size = 0
    archive.addfile(info)
PY
dot_hash="$(sha256sum -- "$dot_tar")"
dot_hash="${dot_hash%% *}"
dot_rc=0
dot_out="$(GUEST_PORTAL_INSTALL_TEST=1 GP_INSTALL_TARBALL="$dot_tar" GP_INSTALL_TARBALL_SHA256="$dot_hash" bash "$install" --plain 2>&1)" || dot_rc=$?
if [[ "$dot_rc" -eq 0 || "$dot_out" != *"unsafe path"* || "$dot_out" == *"DOTDOT_RAN"* ]]; then
  note "FAIL exact .. tarball member was not refused: ${dot_out}"
  fail=1
fi
rm -f "$dot_setup" "$dot_tar"
# An imported builtin function must not leave the unset loop spinning.
builtin_env="$(mktemp)"
cat > "$builtin_env" <<'EOF'
builtin() { return 0; }
EOF
builtin_rc=0
builtin_out="$(timeout 10 env BASH_ENV="$builtin_env" bash "$install" --plain 2>&1)" || builtin_rc=$?
if [[ "$builtin_rc" -eq 0 || "$builtin_rc" -eq 124 || "$builtin_out" != *"imported functions could not be cleared"* ]]; then
  note "FAIL imported builtin function did not stop the unset loop: rc=${builtin_rc} ${builtin_out}"
  fail=1
fi
rm -f "$builtin_env"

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
  note "FAIL HTTPS_PROXY was not used for the install.sh download"
  fail=1
fi
for proxy_name in HTTPS_PROXY HTTP_PROXY NO_PROXY https_proxy http_proxy no_proxy; do
  if ! grep -q "$proxy_name" "$setup"; then
    note "FAIL setup.sh does not keep ${proxy_name}"
    fail=1
  fi
done
proxy_re="$(sed -n "s/^[[:space:]]*_gp_proxy_re='\\(.*\\)'$/\\1/p" "$setup" | head -n 1)"
if [[ -z "$proxy_re" ]]; then
  note "FAIL setup.sh has no proxy allowlist"
  fail=1
else
  if [[ ! "http://127.0.0.1:${proxy_port}" =~ $proxy_re ]]; then
    note "FAIL setup.sh proxy allowlist rejects a plain proxy URL"
    fail=1
  fi
  if [[ "http://127.0.0.1:${proxy_port}\$x" =~ $proxy_re ]]; then
    note "FAIL setup.sh proxy allowlist accepts a value containing \$"
    fail=1
  fi
  if [[ "http://127.0.0.1:${proxy_port};id" =~ $proxy_re ]]; then
    note "FAIL setup.sh proxy allowlist accepts a value containing ;"
    fail=1
  fi
fi
kill "$proxy_pid" 2>/dev/null || true
wait "$proxy_pid" 2>/dev/null || true
rm -rf "$proxy_dir"

# A valid proxy reaches the extracted setup. An invalid one is dropped.
proxy_setup="$(mktemp)"
cat > "$proxy_setup" <<'EOF'
#!/usr/bin/env bash
printf 'PROXY_SEEN:%s\n' "${HTTPS_PROXY-unset}"
EOF
proxy_tar="$(mktemp)"
make_fixture_tarball "$proxy_tar" "$proxy_setup"
proxy_hash="$(sha256sum -- "$proxy_tar")"
proxy_hash="${proxy_hash%% *}"
proxy_ok_out="$(HTTPS_PROXY='http://127.0.0.1:9' GUEST_PORTAL_INSTALL_TEST=1 GP_INSTALL_TARBALL="$proxy_tar" GP_INSTALL_TARBALL_SHA256="$proxy_hash" bash "$install" --plain 2>&1)" || true
if [[ "$proxy_ok_out" != *"PROXY_SEEN:http://127.0.0.1:9"* ]]; then
  note "FAIL valid HTTPS_PROXY did not reach setup: ${proxy_ok_out}"
  fail=1
fi
proxy_bad_out="$(HTTPS_PROXY='http://127.0.0.1:9;id' GUEST_PORTAL_INSTALL_TEST=1 GP_INSTALL_TARBALL="$proxy_tar" GP_INSTALL_TARBALL_SHA256="$proxy_hash" bash "$install" --plain 2>&1)" || true
if [[ "$proxy_bad_out" != *"ignoring HTTPS_PROXY"* || "$proxy_bad_out" != *"PROXY_SEEN:unset"* || "$proxy_bad_out" == *"PROXY_SEEN:http://127.0.0.1:9;id"* ]]; then
  note "FAIL invalid HTTPS_PROXY was not rejected: ${proxy_bad_out}"
  fail=1
fi
rm -f "$proxy_setup" "$proxy_tar"
if ! grep -q 'clear || true' "$setup"; then
  note "FAIL setup.sh clear can abort when TERM=dumb and no terminal is available"
  fail=1
fi

readme="${root}/README.md"
# shellcheck disable=SC2016
if ! grep -Fq 'curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/install.sh | bash' "$readme"; then
  note "FAIL README dropped the one-liner form"
  fail=1
fi
if ! grep -Fq 'curl -fsSLO https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/install.sh' "$readme"; then
  note "FAIL README dropped the download, verify, and run alternative"
  fail=1
fi
if ! grep -Fq 'sha256sum -c -' "$readme"; then
  note "FAIL README does not show the install.sh checksum check"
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
if grep -Fq 'guest-portal/main/install.sh' "$deploy" || grep -Fq 'a214e649ca1b09dcb8fdc74a91f135629d0bd07a030784d3905446e779855fe4' "$deploy"; then
  note "FAIL DEPLOY.md still points at main or the old install.sh hash"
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

# A BASH_ENV file that plants readonly main and other functions must not
# change the installer. The fixture setup prints SETUP_RAN only if it runs.
prompt_setup="$(mktemp)"
{
  printf '%s\n' '#!/usr/bin/env bash'
  sed -n '/^gp_tty_can_open()/,/^}/p' "$setup"
  sed -n '/^gp_read_reply()/,/^}/p' "$setup"
  cat <<'EOF'
printf 'PROMPT_READY\n'
answer=""
gp_read_reply answer 0 "Answer: " || true
printf 'GOT_ANSWER:%s\n' "$answer"
EOF
} > "$prompt_setup"
prompt_tar="$(mktemp)"
make_fixture_tarball "$prompt_tar" "$prompt_setup"
prompt_hash="$(sha256sum -- "$prompt_tar")"
prompt_hash="${prompt_hash%% *}"

ok_setup="$(mktemp)"
cat > "$ok_setup" <<'EOF'
#!/usr/bin/env bash
if declare -F main >/dev/null 2>&1 || declare -F sha256sum >/dev/null 2>&1; then
  printf 'PLANTED_FUNCTION\n'
  exit 1
fi
printf 'SETUP_RAN\n'
EOF
ok_tar="$(mktemp)"
make_fixture_tarball "$ok_tar" "$ok_setup"
ok_hash="$(sha256sum -- "$ok_tar")"
ok_hash="${ok_hash%% *}"

bash_env_file="$(mktemp)"
cat > "$bash_env_file" <<'EOF'
exit() { printf 'PLANTED_EXIT\n'; return 0; }
readonly -f exit
read() { printf 'PLANTED_READ\n'; return 0; }
readonly -f read
sha256sum() { printf '%s  planted\n' "0000000000000000000000000000000000000000000000000000000000000000"; return 0; }
readonly -f sha256sum
EOF
bash_env_rc=0
bash_env_out="$(BASH_ENV="$bash_env_file" GUEST_PORTAL_INSTALL_TEST=1 GP_INSTALL_TARBALL="$ok_tar" GP_INSTALL_TARBALL_SHA256="0000000000000000000000000000000000000000000000000000000000000000" bash "$install" --plain 2>&1)" || bash_env_rc=$?
if [[ "$bash_env_rc" -eq 0 || "$bash_env_out" != *"SHA-256 does not match the pinned hash"* || "$bash_env_out" == *"SETUP_RAN"* || "$bash_env_out" == *"PLANTED_EXIT"* || "$bash_env_out" == *"PLANTED_READ"* ]]; then
  note "FAIL BASH_ENV exit/read/sha256sum overrides bypassed the checksum refusal: ${bash_env_out}"
  fail=1
fi

# Passing checksum, curl | bash style, leftover pipe bytes must not become answers.
pipe_out="$(
  # shellcheck disable=SC2016
  INSTALL="$install" PROMPT_TAR="$prompt_tar" PROMPT_HASH="$prompt_hash" timeout 20 bash -c '
    { cat "$INSTALL"; printf "LEFTOVER_PIPE_BYTES\n"; } | GUEST_PORTAL_INSTALL_TEST=1 GP_INSTALL_TARBALL="$PROMPT_TAR" GP_INSTALL_TARBALL_SHA256="$PROMPT_HASH" bash -s -- --plain
  ' 2>&1
)" || true
if [[ "$pipe_out" != *"PROMPT_READY"* ]]; then
  note "FAIL curl | bash did not reach a prompt: ${pipe_out}"
  fail=1
fi
if [[ "$pipe_out" == *"GOT_ANSWER:LEFTOVER_PIPE_BYTES"* || "$pipe_out" == *"LEFTOVER_PIPE_BYTES"* && "$pipe_out" != *"PROMPT_READY"* ]]; then
  note "FAIL leftover pipe bytes were taken as an answer: ${pipe_out}"
  fail=1
fi
if [[ "$pipe_out" == *"GOT_ANSWER:LEFTOVER_PIPE_BYTES"* ]]; then
  note "FAIL leftover pipe bytes were taken as an answer: ${pipe_out}"
  fail=1
fi

# No controlling terminal, through the real installer path.
notty_rc=0
notty_out="$(
  # shellcheck disable=SC2016
  INSTALL="$install" PROMPT_TAR="$prompt_tar" PROMPT_HASH="$prompt_hash" timeout 15 setsid -w bash -c '
    GUEST_PORTAL_INSTALL_TEST=1 GP_INSTALL_TARBALL="$PROMPT_TAR" GP_INSTALL_TARBALL_SHA256="$PROMPT_HASH" bash "$INSTALL" --plain
  ' </dev/null 2>&1
)" || notty_rc=$?
if [[ "$notty_rc" -eq 124 ]]; then
  note "FAIL installer hung when no terminal was available"
  fail=1
fi
if [[ "$notty_out" != *"PROMPT_READY"* || "$notty_out" != *"No terminal is available for prompts"* || "$notty_out" == *"GOT_ANSWER:LEFTOVER"* ]]; then
  note "FAIL installer did not fall back when no terminal was available: ${notty_out}"
  fail=1
fi

# Under a pty, typed input is an answer and is never executed as shell.
pty_out="$(
  INSTALL="$install" PROMPT_TAR="$prompt_tar" PROMPT_HASH="$prompt_hash" timeout 20 python3 - <<'PY'
import os, pty, select, signal, sys, time
deadline = time.time() + 12
pid, fd = pty.fork()
if pid == 0:
    os.environ["GUEST_PORTAL_INSTALL_TEST"] = "1"
    os.environ["GP_INSTALL_TARBALL"] = os.environ["PROMPT_TAR"]
    os.environ["GP_INSTALL_TARBALL_SHA256"] = os.environ["PROMPT_HASH"]
    os.execvp("bash", ["bash", os.environ["INSTALL"], "--plain"])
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
    if not sent and b"Answer:" in text:
        os.write(fd, b"echo INJECTED_OUTPUT\n")
        sent = True
    waited, _status = os.waitpid(pid, os.WNOHANG)
    if waited == pid:
        break
else:
    os.kill(pid, signal.SIGKILL)
    os.waitpid(pid, 0)
    sys.stderr.write("pty install timed out\n")
    sys.exit(1)
sys.stdout.buffer.write(b"".join(chunks))
PY
)" || pty_rc=$?
pty_rc=${pty_rc:-0}
if [[ "$pty_out" != *"GOT_ANSWER:echo INJECTED_OUTPUT"* ]]; then
  note "FAIL typed pty input was not taken as an answer: ${pty_out}"
  fail=1
fi
if printf '%s\n' "$pty_out" | grep -qx 'INJECTED_OUTPUT'; then
  note "FAIL typed terminal text was executed as shell: ${pty_out}"
  fail=1
fi
# The trusted-proxy prompt, under the real installer path, reads the tty.
proxy_setup="$(mktemp)"
{
  printf '%s\n' '#!/usr/bin/env bash'
  printf '%s\n' 'INFO=""' 'YW=""' 'CL=""'
  sed -n '/^gp_tty_can_open()/,/^}/p' "$setup"
  sed -n '/^gp_read_reply()/,/^}/p' "$setup"
  sed -n '/^gp_warn_setup_proxy_skip()/,/^}/p' "$setup"
  cat <<'EOF'
gp_validate_setup_proxy() { printf '%s' "$1"; }
EOF
  sed -n '/^gp_prompt_trusted_proxy()/,/^}/p' "$setup"
  cat <<'EOF'
proxy_answer=""
if proxy_answer="$(gp_prompt_trusted_proxy "")"; then
  printf 'PROXY:%s\n' "$proxy_answer"
else
  printf 'PROXY_SKIP\n'
fi
EOF
} > "$proxy_setup"
proxy_tar="$(mktemp)"
make_fixture_tarball "$proxy_tar" "$proxy_setup"
proxy_hash="$(sha256sum -- "$proxy_tar")"
proxy_hash="${proxy_hash%% *}"
proxy_pty_out="$(
  INSTALL="$install" PROXY_TAR="$proxy_tar" PROXY_HASH="$proxy_hash" timeout 20 python3 - <<'PY'
import os, pty, select, signal, sys, time
deadline = time.time() + 12
pid, fd = pty.fork()
if pid == 0:
    os.environ["GUEST_PORTAL_INSTALL_TEST"] = "1"
    os.environ["GP_INSTALL_TARBALL"] = os.environ["PROXY_TAR"]
    os.environ["GP_INSTALL_TARBALL_SHA256"] = os.environ["PROXY_HASH"]
    os.execvp("bash", ["bash", os.environ["INSTALL"], "--plain"])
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
    if not sent and b"Reverse proxy" in text:
        os.write(fd, b"192.0.2.8\n")
        sent = True
    waited, _status = os.waitpid(pid, os.WNOHANG)
    if waited == pid:
        break
else:
    os.kill(pid, signal.SIGKILL)
    os.waitpid(pid, 0)
    sys.stderr.write("trusted-proxy pty install timed out\n")
    sys.exit(1)
sys.stdout.buffer.write(b"".join(chunks))
PY
)" || proxy_pty_rc=$?
proxy_pty_rc=${proxy_pty_rc:-0}
if [[ "$proxy_pty_out" != *"PROXY:192.0.2.8"* ]]; then
  note "FAIL trusted-proxy prompt did not read the typed tty answer: ${proxy_pty_out}"
  fail=1
fi
rm -f "$proxy_setup" "$proxy_tar"

# The parent removes its temp directory after success, failure, and SIGINT.
install_dirs() {
  find /tmp -maxdepth 1 -type d -name 'guest-portal-install.*' -user "$(id -un)" | sort
}
before_dirs="$(install_dirs)"
ok_rc=0
GUEST_PORTAL_INSTALL_TEST=1 GP_INSTALL_TARBALL="$ok_tar" GP_INSTALL_TARBALL_SHA256="$ok_hash" bash "$install" --plain >/dev/null 2>&1 || ok_rc=$?
if [[ "$ok_rc" -ne 0 ]]; then
  note "FAIL successful install.sh exited ${ok_rc}"
  fail=1
fi
if [[ "$(install_dirs)" != "$before_dirs" ]]; then
  note "FAIL temp directory remained after a successful install"
  fail=1
fi
GUEST_PORTAL_INSTALL_TEST=1 GP_INSTALL_TARBALL="$ok_tar" GP_INSTALL_TARBALL_SHA256="0000000000000000000000000000000000000000000000000000000000000000" bash "$install" --plain >/dev/null 2>&1 || true
if [[ "$(install_dirs)" != "$before_dirs" ]]; then
  note "FAIL temp directory remained after a failed install"
  fail=1
fi
sleep_setup="$(mktemp)"
printf '#!/usr/bin/env bash\nsleep 30\n' > "$sleep_setup"
sleep_tar="$(mktemp)"
make_fixture_tarball "$sleep_tar" "$sleep_setup"
sleep_hash="$(sha256sum -- "$sleep_tar")"
sleep_hash="${sleep_hash%% *}"
set -m
GUEST_PORTAL_INSTALL_TEST=1 GP_INSTALL_TARBALL="$sleep_tar" GP_INSTALL_TARBALL_SHA256="$sleep_hash" bash "$install" --plain >/dev/null 2>&1 &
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
  note "FAIL install did not create a temp directory before SIGINT"
  fail=1
fi
if [[ "$sleep_rc" -ne 130 ]]; then
  note "FAIL SIGINT did not exit 130: ${sleep_rc}"
  fail=1
fi
if [[ "$(install_dirs)" != "$before_dirs" ]]; then
  note "FAIL temp directory remained after SIGINT"
  fail=1
fi
rm -f "$prompt_setup" "$prompt_tar" "$ok_setup" "$ok_tar" "$bash_env_file" "$sleep_setup" "$sleep_tar"

if [[ "$fail" -ne 0 ]]; then
  note "readout tests failed"
  exit 1
fi
printf 'readout tests passed\n'
