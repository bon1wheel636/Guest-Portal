#!/usr/bin/env bash
# Admin command and login-message tests. No network, no running server.
# Usage: bash scripts/test-admin-cli.sh
# Tests that use sudo change system state and are skipped unless
# GP_TEST_ALLOW_SYSTEM_CHANGES=1 is set and passwordless sudo works.

set -euo pipefail

WORKSPACE="$(cd "$(dirname "$0")/.." && pwd)"
CLI="${WORKSPACE}/scripts/updateguest.sh"
MOTD="${WORKSPACE}/scripts/motd/guest-portal-motd"
PROFILE="${WORKSPACE}/scripts/motd/guest-portal-profile.sh"

PASSED=0
FAILED=0
SKIPPED=0

pass() {
  echo "PASS: $1"
  PASSED=$((PASSED + 1))
}

fail() {
  echo "FAIL: $1" >&2
  FAILED=$((FAILED + 1))
}

skip() {
  echo "SKIP: $1"
  SKIPPED=$((SKIPPED + 1))
}

assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    pass "$desc"
  else
    fail "$desc (expected '${expected}', got '${actual}')"
  fi
}

assert_contains() {
  local desc="$1" haystack="$2" needle="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    pass "$desc"
  else
    fail "$desc (missing '${needle}')"
  fi
}

assert_not_contains() {
  local desc="$1" haystack="$2" needle="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    fail "$desc (unexpected '${needle}')"
  else
    pass "$desc"
  fi
}

# Follow the admin command so helpers it defines count as used here.
# shellcheck source=updateguest.sh
source "$CLI"

# Every sudo test changes system state or runs code as root. Run them only
# when asked: GP_TEST_ALLOW_SYSTEM_CHANGES=1 and passwordless sudo.
gp_test_can_sudo() {
  [[ "${GP_TEST_ALLOW_SYSTEM_CHANGES:-}" == "1" ]] || return 1
  sudo -n true >/dev/null 2>&1
}

test_version_files_match() {
  local pkg script
  pkg="$(sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "${WORKSPACE}/package.json" | head -n 1)"
  script="$(sed -n 's/^GUEST_PORTAL_VERSION="\([^"]*\)".*/\1/p' "$CLI" | head -n 1)"
  assert_eq "package.json version is 1.5.0" "1.5.0" "$pkg"
  assert_eq "script fallback version matches package.json" "$pkg" "$script"
}

test_help_and_version_without_root() {
  local help version
  help="$(bash "$CLI" --help)"
  assert_contains "help lists updateguest update -y" "$help" "updateguest update -y"
  assert_contains "help lists --version" "$help" "--version"
  assert_contains "help lists status" "$help" "updateguest status"
  assert_not_contains "help does not re-exec sudo" "$help" "Re-running with sudo"
  version="$(bash "$CLI" --version)"
  assert_contains "version prints the fallback" "$version" "updateguest 1.5.0"
  assert_not_contains "version does not re-exec sudo" "$version" "Re-running with sudo"

  local app settings out
  app="$(mktemp -d)"
  settings="$(mktemp)"
  printf '{\n  "version": "9.9.9"\n}\n' > "${app}/package.json"
  printf 'GUEST_PORTAL_DIR=%s\n' "$app" > "$settings"
  out="$(GUEST_PORTAL_SETTINGS="$settings" bash "$CLI" version)"
  assert_eq "version reads package.json from the configured install dir" "updateguest 9.9.9" "$out"
  rm -rf "$app" "$settings"
}

test_root_ignores_env_overrides() {
  if grep -q 'GUEST_PORTAL_CLI_TEST' "$CLI"; then
    fail "shipped CLI has no GUEST_PORTAL_CLI_TEST hook"
  else
    pass "shipped CLI has no GUEST_PORTAL_CLI_TEST hook"
  fi
  if gp_test_can_sudo; then
    local got cache_path
    got="$(sudo -n env GUEST_PORTAL_DEFAULT_DIR=/tmp/should-not-stick GUEST_PORTAL_SETTINGS=/tmp/no-such-settings bash -c 'source "$1"; gp_configured_install_dir' bash "$CLI")"
    assert_eq "root ignores install-dir env overrides" "/opt/guest-portal" "$got"
    cache_path="$(sudo -n env GUEST_PORTAL_UPDATE_CACHE=/tmp/should-not-stick bash -c 'source "$1"; gp_update_cache_file' bash "$CLI")"
    assert_eq "root ignores update-cache env override" "/var/cache/guest-portal/update-check" "$cache_path"
    local motd_cache
    motd_cache="$(sudo -n env GUEST_PORTAL_UPDATE_CACHE=/tmp/should-not-stick GUEST_PORTAL_MOTD_SOURCED=1 bash -c 'source "$1"; guest_portal_motd_cache_file' bash "$MOTD")"
    assert_eq "root login note ignores update-cache env override" "/var/cache/guest-portal/update-check" "$motd_cache"
  else
    skip "root env-override checks need GP_TEST_ALLOW_SYSTEM_CHANGES=1 and passwordless sudo"
  fi

  local shim_dir shim_log output status
  shim_dir="$(mktemp -d)"
  shim_log="${shim_dir}/args"
  cat > "${shim_dir}/sudo" <<EOF
#!/bin/bash
printf '%s\n' "\$@" > "${shim_log}"
exit 0
EOF
  chmod 755 "${shim_dir}/sudo"
  set +e
  output="$(PATH="${shim_dir}:${PATH}" bash "$CLI" --install-admin 2>&1)"
  status=$?
  set -e
  if [[ "$status" -eq 0 && "$output" == *"Re-running with sudo"* && -f "$shim_log" ]]; then
    pass "--install-admin re-execs through sudo when not root"
  else
    fail "--install-admin re-execs through sudo when not root (status ${status}: ${output})"
  fi
  rm -rf "$shim_dir"
}

test_argument_passthrough() {
  local recorded
  recorded="$(bash -c '
    source "$1"
    run_update() { printf "%s\n" "$@"; }
    dispatch update --backup --dry-run
  ' bash "$CLI")"
  assert_eq "update subcommand forwards arguments unchanged" $'--backup\n--dry-run' "$recorded"
}

test_motd_shellcheck() {
  local script
  if ! command -v shellcheck >/dev/null 2>&1; then
    fail "shellcheck covers the login note scripts"
    return
  fi
  for script in "${WORKSPACE}/scripts/motd/"*; do
    if shellcheck -x "$script"; then
      pass "shellcheck $(basename "$script")"
    else
      fail "shellcheck $(basename "$script")"
    fi
  done
}

test_sudo_reexec() {
  local root sudo_bin sudo_log output status
  root="$(mktemp -d)"
  sudo_bin="${root}/sudo"
  sudo_log="${root}/sudo-args"
  cat > "$sudo_bin" <<EOF
#!/bin/bash
printf '%s\n' "\$@" > "${sudo_log}"
exit 0
EOF
  chmod 755 "$sudo_bin"

  set +e
  output="$(PATH="${root}:${PATH}" bash "$CLI" update --backup --dry-run 2>&1)"
  status=$?
  set -e
  if [[ "$status" -eq 0 ]]; then
    pass "non-root update exits through the sudo stand-in"
  else
    fail "non-root update exits through the sudo stand-in (status ${status})"
  fi
  assert_contains "sudo re-exec prints a message" "$output" "Guest Portal admin needs root. Re-running with sudo..."
  local args
  args="$(cat "$sudo_log")"
  assert_eq "sudo receives the original arguments unchanged" "$(printf '%s\n' -- env GUEST_PORTAL_SUDO_REEXEC=1 "$CLI" update --backup --dry-run)" "$args"

  rm -f "$sudo_log"
  set +e
  output="$(PATH="${root}:${PATH}" GUEST_PORTAL_SUDO_REEXEC=1 bash "$CLI" status 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "a second sudo hop is refused"
  else
    fail "a second sudo hop is refused (status ${status})"
  fi
  assert_contains "second hop reports that root is required" "$output" "must be run as root"
  if [[ -f "$sudo_log" ]]; then
    fail "second hop does not call sudo again"
  else
    pass "second hop does not call sudo again"
  fi
  rm -rf "$root"
}

test_install_dir_resolution() {
  local settings app got
  settings="$(mktemp)"
  app="$(mktemp -d)"
  printf 'GUEST_PORTAL_DIR=%s\n' "$app" > "$settings"
  got="$(GUEST_PORTAL_SETTINGS="$settings" gp_configured_install_dir)"
  assert_eq "settings file selects the install directory" "$app" "$got"

  printf 'GUEST_PORTAL_DIR=/tmp/../etc\n' > "$settings"
  got="$(GUEST_PORTAL_SETTINGS="$settings" GUEST_PORTAL_DEFAULT_DIR=/opt/guest-portal gp_configured_install_dir)"
  assert_eq "path with .. falls back to the default" "/opt/guest-portal" "$got"

  printf '%s\n' "GUEST_PORTAL_DIR=\$(printf hi)" > "$settings"
  got="$(GUEST_PORTAL_SETTINGS="$settings" GUEST_PORTAL_DEFAULT_DIR=/opt/guest-portal gp_configured_install_dir)"
  assert_eq "command substitution falls back to the default" "/opt/guest-portal" "$got"

  printf 'GUEST_PORTAL_DIR=relative/path\n' > "$settings"
  got="$(GUEST_PORTAL_SETTINGS="$settings" GUEST_PORTAL_DEFAULT_DIR=/opt/guest-portal gp_configured_install_dir)"
  assert_eq "relative path falls back to the default" "/opt/guest-portal" "$got"

  got="$(GUEST_PORTAL_SETTINGS="${settings}.missing" GUEST_PORTAL_DEFAULT_DIR=/opt/guest-portal gp_configured_install_dir)"
  assert_eq "missing settings file falls back to the default" "/opt/guest-portal" "$got"

  local dir file
  dir="$(mktemp -d)"
  gp_ensure_settings_local "$dir"
  assert_eq "new settings file records the install directory" "GUEST_PORTAL_DIR=${dir}" "$(grep '^GUEST_PORTAL_DIR=' "${dir}/settings.local")"
  assert_eq "new settings file enables the login message" "GUEST_PORTAL_MOTD=1" "$(grep '^GUEST_PORTAL_MOTD=' "${dir}/settings.local")"
  file="$(cat "${dir}/settings.local")"
  gp_ensure_settings_local "$dir"
  assert_eq "writing settings again does not duplicate keys" "$file" "$(cat "${dir}/settings.local")"
  printf 'GUEST_PORTAL_MOTD=0\n' > "${dir}/settings.local"
  gp_ensure_settings_local "$dir"
  assert_eq "opt-out is kept" "1" "$(grep -c '^GUEST_PORTAL_MOTD=0$' "${dir}/settings.local")"
  assert_eq "opt-out is not overwritten with enabled" "0" "$(grep -c '^GUEST_PORTAL_MOTD=1$' "${dir}/settings.local" || true)"
  assert_eq "missing directory key is filled in" "GUEST_PORTAL_DIR=${dir}" "$(grep '^GUEST_PORTAL_DIR=' "${dir}/settings.local")"
  rm -rf "$app" "$dir"
  rm -f "$settings"
}

test_settings_and_cache_are_not_followed() {
  local dir real link out status mode owner
  dir="$(mktemp -d)"
  real="$(mktemp -d)"
  printf 'secret-target\n' > "${real}/settings.local"
  ln -s "${real}/settings.local" "${dir}/settings.local"
  set +e
  out="$(gp_ensure_settings_local "$dir" 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "symlinked settings.local is refused"
  else
    fail "symlinked settings.local is refused (status ${status})"
  fi
  assert_contains "symlink refusal names the settings file" "$out" "symlink"
  assert_eq "symlink target was not modified" "secret-target" "$(cat "${real}/settings.local")"

  local parent_link
  parent_link="$(mktemp -d)"
  ln -s "$real" "${parent_link}/via-link"
  set +e
  out="$(gp_ensure_settings_local "${parent_link}/via-link" 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "symlinked settings directory is refused"
  else
    fail "symlinked settings directory is refused"
  fi
  assert_eq "directory symlink target was not modified" "secret-target" "$(cat "${real}/settings.local")"

  local cache_dir cache_target
  cache_dir="$(mktemp -d)"
  cache_target="$(mktemp)"
  printf 'cache-secret\n' > "$cache_target"
  ln -s "$cache_target" "${cache_dir}/update-check"
  set +e
  out="$(APP_PATH="${dir}/not-a-repo" GUEST_PORTAL_UPDATE_CACHE="${cache_dir}/update-check" gp_refresh_update_cache 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "symlinked update cache is refused"
  else
    fail "symlinked update cache is refused"
  fi
  assert_contains "cache refusal names a symlink" "$out" "symlink"
  assert_eq "cache symlink target was not modified" "cache-secret" "$(cat "$cache_target")"

  local cache_parent
  cache_parent="$(mktemp -d)"
  ln -s "$cache_dir" "${cache_parent}/linked"
  set +e
  out="$(APP_PATH="${dir}/not-a-repo" GUEST_PORTAL_UPDATE_CACHE="${cache_parent}/linked/update-check" gp_refresh_update_cache 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "symlinked update cache directory is refused"
  else
    fail "symlinked update cache directory is refused"
  fi

  gp_ensure_settings_local "$real"
  mode="$(stat -c '%a' "${real}/settings.local")"
  if [[ $((8#$mode & 022)) -eq 0 ]]; then
    pass "settings.local is not group- or other-writable (${mode})"
  else
    fail "settings.local is not group- or other-writable (${mode})"
  fi
  if gp_test_can_sudo; then
    local before moved
    before="$(stat -c '%a %u' "${real}/settings.local")"
    moved="/var/lib/guest-portal/settings.local"
    sudo -n rm -f "$moved"
    sudo -n bash -c 'source "$1"; gp_ensure_settings_local "$2"' bash "$CLI" "$real"
    assert_eq "root does not chmod the checkout settings file" "$before" "$(stat -c '%a %u' "${real}/settings.local")"
    if [[ -f "$moved" && ! -L "$moved" ]]; then
      owner="$(stat -c '%u:%g' "$moved")"
      mode="$(stat -c '%a' "$moved")"
      assert_eq "migrated settings.local is root-owned" "0:0" "$owner"
      if [[ $((8#$mode & 022)) -eq 0 ]]; then
        pass "migrated settings.local is not group- or other-writable (${mode})"
      else
        fail "migrated settings.local is not group- or other-writable (${mode})"
      fi
    else
      fail "settings.local was migrated to /var/lib/guest-portal"
    fi
    sudo -n rm -f "$moved"
  else
    skip "root ownership check needs GP_TEST_ALLOW_SYSTEM_CHANGES=1 and passwordless sudo"
  fi
  rm -rf "$dir" "$real" "$parent_link" "$cache_dir" "$cache_parent" "$cache_target"
}

test_refuses_foreign_command() {
  local src dest foreign legacy
  src="$(mktemp)"
  dest="$(mktemp)"
  printf '# guest-portal-managed-command\necho ours\n' > "$src"
  printf 'not guest portal\n' > "$dest"
  gp_install_managed_copy "$src" "$dest" 755 >/dev/null
  assert_eq "a foreign file is not overwritten" "not guest portal" "$(cat "$dest")"

  legacy="$(mktemp)"
  printf '# Guest Portal in-container maintenance utility.\necho old\n' > "$legacy"
  gp_install_managed_copy "$src" "$legacy" 755 >/dev/null
  assert_contains "an older Guest Portal command can be refreshed" "$(cat "$legacy")" "guest-portal-managed-command"

  foreign="$(mktemp -d)"
  gp_install_managed_copy "$src" "${foreign}/updateguest" 755 >/dev/null
  assert_contains "a new path is installed" "$(cat "${foreign}/updateguest")" "guest-portal-managed-command"
  if [[ -e "${foreign}/update" ]]; then
    fail "install does not create a bare update command"
  else
    pass "install does not create a bare update command"
  fi
  rm -rf "$src" "$dest" "$legacy" "$foreign"
}

test_trusted_install_sources() {
  local repo dest out status owner mode
  repo="$(mktemp -d)"
  dest="$(mktemp -d)"
  git init -q -b main "$repo"
  git -C "$repo" config user.email "updateguest-test@example.com"
  git -C "$repo" config user.name "updateguest test"
  mkdir -p "$repo/scripts/motd"
  printf '%s\n' '#!/bin/bash' '# guest-portal-managed-command' 'echo trusted' > "$repo/scripts/updateguest.sh"
  printf '%s\n' '#!/bin/sh' '# guest-portal-managed-command' 'echo motd' > "$repo/scripts/motd/guest-portal-motd"
  git -C "$repo" add scripts/updateguest.sh scripts/motd/guest-portal-motd
  git -C "$repo" commit -q -m 'trusted sources'

  if gp_source_is_trusted "$repo/scripts/updateguest.sh"; then
    fail "a clean git HEAD file in a user-owned checkout is not trusted"
  else
    pass "a clean git HEAD file in a user-owned checkout is not trusted"
  fi
  set +e
  out="$(gp_install_root_copy "$repo/scripts/updateguest.sh" "${dest}/rejected" 755 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne 0 && ! -e "${dest}/rejected" ]]; then
    pass "a checkout file matching git HEAD is refused"
  else
    fail "a checkout file matching git HEAD is refused (status ${status})"
  fi
  assert_contains "refusal says the source is not root-owned" "$out" "not a root-owned locked file"

  local untracked
  untracked="${repo}/scripts/motd/extra.sh"
  printf '%s\n' '#!/bin/sh' 'echo extra' > "$untracked"
  chmod 666 "$untracked"
  if gp_source_is_trusted "$untracked"; then
    fail "an untracked writable file is not trusted"
  else
    pass "an untracked writable file is not trusted"
  fi

  if gp_source_is_trusted /etc/passwd; then
    pass "a root-owned locked file is trusted"
  else
    skip "no root-owned /etc/passwd to use as a trusted source"
    rm -rf "$repo" "$dest"
    return
  fi
  gp_install_root_copy /etc/passwd "${dest}/copy" 644
  assert_contains "a root-owned source is installed" "$(cat "${dest}/copy")" "root:"

  local target link
  target="${dest}/real-motd"
  printf '%s\n' 'original' > "$target"
  link="${dest}/linked-motd"
  ln -s "$target" "$link"
  set +e
  out="$(gp_install_root_copy /etc/passwd "$link" 755 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "symlink destination is refused"
  else
    fail "symlink destination is refused"
  fi
  assert_eq "symlink destination target was not replaced" "original" "$(cat "$target")"

  if gp_test_can_sudo; then
    local rooted
    rooted="${dest}/rooted"
    sudo -n bash -c 'source "$1"; gp_install_root_copy /etc/passwd "$2" 755' bash "$CLI" "$rooted"
    owner="$(stat -c '%u:%g' "$rooted")"
    mode="$(stat -c '%a' "$rooted")"
    assert_eq "installed command is root-owned" "0:0" "$owner"
    assert_eq "installed command mode is 0755" "755" "$mode"
  else
    skip "root install ownership check needs GP_TEST_ALLOW_SYSTEM_CHANGES=1 and passwordless sudo"
  fi
  rm -rf "$repo" "$dest"
}

test_set_source_strips_origin_prefix() {
  local repo out status
  repo="$(mktemp -d)"
  git init -q -b main "$repo"
  git -C "$repo" remote add origin https://example.com/guest-portal.git
  git -C "$repo" remote add upstream https://example.com/other.git

  out="$(REPO="$repo" bash -c '
    source "$1"
    require_root() { :; }
    resolve_app_dir() { printf "%s" "$REPO"; }
    gp_write_source_conf() { printf "recorded branch=%s\n" "$2"; }
    gp_legacy_source_conf() { printf "%s\n" /nonexistent/source.conf; }
    run_set_source https://example.com/guest-portal.git origin/main
  ' bash "$CLI" 2>&1)"
  assert_contains "set-source stores origin/main as main" "$out" "recorded branch=main"
  assert_not_contains "set-source does not store the origin/ prefix" "$out" "branch=origin/main"

  out="$(REPO="$repo" bash -c '
    source "$1"
    require_root() { :; }
    resolve_app_dir() { printf "%s" "$REPO"; }
    gp_write_source_conf() { printf "recorded branch=%s\n" "$2"; }
    gp_legacy_source_conf() { printf "%s\n" /nonexistent/source.conf; }
    run_set_source https://example.com/guest-portal.git origin/feature/login
  ' bash "$CLI" 2>&1)"
  assert_contains "set-source stores origin/feature/login as feature/login" "$out" "recorded branch=feature/login"

  set +e
  out="$(REPO="$repo" bash -c '
    source "$1"
    require_root() { :; }
    resolve_app_dir() { printf "%s" "$REPO"; }
    gp_write_source_conf() { printf "recorded branch=%s\n" "$2"; }
    gp_legacy_source_conf() { printf "%s\n" /nonexistent/source.conf; }
    run_set_source https://example.com/guest-portal.git upstream/main
  ' bash "$CLI" 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "set-source refuses upstream/main when upstream is a remote"
  else
    fail "set-source refuses upstream/main when upstream is a remote"
  fi
  assert_contains "refusal names the other remote" "$out" "upstream"
  assert_not_contains "a refused remote prefix is not recorded" "$out" "recorded branch="

  out="$(REPO="$repo" bash -c '
    source "$1"
    require_root() { :; }
    resolve_app_dir() { printf "%s" "$REPO"; }
    gp_write_source_conf() { printf "recorded branch=%s\n" "$2"; }
    gp_legacy_source_conf() { printf "%s\n" /nonexistent/source.conf; }
    run_set_source https://example.com/guest-portal.git release/1.4
  ' bash "$CLI" 2>&1)"
  assert_contains "a slash branch that is not a remote is kept" "$out" "recorded branch=release/1.4"
  rm -rf "$repo"
}

test_security_pass() {
  local body repo out status mode dest real
  body="$(sed -n '/^run_update()/,/^}/p' "$CLI")"
  assert_contains "update deploys the verified tree" "$body" "gp_deploy_verified_tree"
  assert_not_contains "update does not git pull through the checkout" "$body" "pull_latest_code"
  if grep -q 'protocol.file.allow=never' "$CLI" && ! grep -q 'protocol.file.allow=user' "$CLI"; then
    pass "root git refuses the file protocol"
  else
    fail "root git refuses the file protocol"
  fi
  body="$(sed -n '/^hash_admin_password()/,/^}/p' "$CLI")"
  assert_contains "password hash runs from /" "$body" "cd /"
  assert_contains "password hash clears NODE_OPTIONS" "$body" "NODE_OPTIONS="
  assert_contains "password hash clears NODE_PATH" "$body" "NODE_PATH="
  assert_contains "password hash runs as the service user" "$body" "run_as_app_user"
  # The needle is the literal checkout path from the old hash command.
  # shellcheck disable=SC2016
  assert_not_contains "password hash does not run node inside the checkout" "$body" 'cd "${APP_PATH}"'
  # The grep pattern is the literal installer snippet, including the escaped dollar.
  # shellcheck disable=SC2016
  if grep -q 'bash "\$script"' setup.sh scripts/setup-container.sh \
    || grep -q '/tmp/guest-portal-updateguest.sh' scripts/setup-container.sh setup.sh \
    || grep -q 'bash /opt/guest-portal/scripts/updateguest.sh' DEPLOY.md; then
    fail "installers and docs do not execute the checkout copy"
  else
    pass "installers and docs do not execute the checkout copy"
  fi

  repo="$(mktemp -d)"
  git init -q -b main "$repo"
  git -C "$repo" config user.email "updateguest-test@example.com"
  git -C "$repo" config user.name "updateguest test"
  git -C "$repo" commit --allow-empty -q -m empty
  git -C "$repo" remote add upstream https://github.com/example/other.git
  set +e
  out="$(REPO="$repo" bash -c '
    source "$1"
    require_root() { :; }
    resolve_app_dir() { printf "%s" "$REPO"; }
    gp_write_source_conf() { printf "recorded branch=%s\n" "$2"; }
    gp_legacy_source_conf() { printf "%s\n" /nonexistent/source.conf; }
    run_set_source https://github.com/example/guest-portal.git origin/main
  ' bash "$CLI" 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "origin/ is not stripped when no remote is named origin"
  else
    fail "origin/ is not stripped when no remote is named origin"
  fi
  assert_contains "refusal says origin is missing" "$out" "no remote named origin"

  git -C "$repo" checkout -q --detach HEAD
  set +e
  out="$(gp_read_checkout_upstream "$repo" 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "a detached HEAD is refused"
  else
    fail "a detached HEAD is refused"
  fi
  assert_contains "detached HEAD is named" "$out" "detached"

  dest="$(mktemp -d)"
  STATE="$dest" bash -c '
    source "$1"
    gp_state_dir() { printf "%s" "$STATE"; }
    gp_ensure_state_dir() { mkdir -p "$STATE"; }
    gp_is_root() { return 1; }
    gp_write_source_conf "https://github.com/example/guest-portal.git" main
  ' bash "$CLI"
  mode="$(stat -c '%a' "${dest}/source.conf")"
  assert_eq "source.conf is mode 0600" "600" "$mode"

  real="$(mktemp)"
  printf '%s\n' '{"adminUser":"kept","adminHash":"old","unifiApiKey":"secret"}' > "$real"
  chmod 600 "$real"
  CONFIG_DIR="$(mktemp -d)"
  ln -s "$real" "${CONFIG_DIR}/config.json"
  set +e
  out="$(write_admin_account newadmin newhash 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "admin config write refuses a symlink"
  else
    fail "admin config write refuses a symlink"
  fi
  assert_eq "symlink target config was not replaced" "kept" "$(CONFIG_FILE="$real" node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(process.env.CONFIG_FILE,"utf8")).adminUser)')"

  if gp_test_can_sudo; then
    local writable hash hook marker
    writable="$(mktemp)"
    sudo -n chown root:root "$writable"
    sudo -n chmod 666 "$writable"
    if gp_source_is_trusted "$writable"; then
      fail "a root-owned group-writable source is refused"
    else
      pass "a root-owned group-writable source is refused"
    fi
    sudo -n rm -f "$writable"
    if [[ -d "${WORKSPACE}/node_modules/bcrypt" ]]; then
      hook="$(mktemp)"
      marker="$(mktemp)"
      rm -f "$marker"
      printf 'require("fs").writeFileSync("%s","loaded\\n")\n' "$marker" > "$hook"
      set +e
      hash="$(sudo -n env PATH="$PATH" bash -c '
        source "$1"
        getent group guestportal >/dev/null 2>&1 || groupadd --system guestportal
        id guestportal >/dev/null 2>&1 || useradd --system --gid guestportal --home-dir /opt/guest-portal --shell /usr/sbin/nologin guestportal
        export NODE_OPTIONS="--require=$2"
        export NODE_PATH="/tmp/gp-evil-modules"
        APP_PATH="$3"
        APP_USER=guestportal
        hash_admin_password "pw-test"
      ' bash "$CLI" "$hook" "$WORKSPACE" 2>/dev/null)"
      status=$?
      set -e
      if [[ "$status" -eq 0 && "$hash" =~ ^\$2[aby]\$[0-9]{2}\$[./A-Za-z0-9]{53}$ ]]; then
        pass "password hash is a bcrypt hash from the service user"
      else
        fail "password hash is a bcrypt hash from the service user (status ${status})"
      fi
      if [[ -e "$marker" ]]; then
        fail "password hash loaded NODE_OPTIONS"
      else
        pass "password hash did not load NODE_OPTIONS"
      fi
      if APP_PATH="$WORKSPACE" HASH="$hash" node -e 'require(process.env.APP_PATH+"/node_modules/bcrypt").compare("pw-test", process.env.HASH).then(function (ok) { process.exit(ok ? 0 : 1); })'; then
        pass "password hash matches the password"
      else
        fail "password hash matches the password"
      fi
      rm -f "$hook" "$marker"
    else
      skip "bcrypt load path needs node_modules/bcrypt"
    fi
  fi
  rm -rf "$repo" "$dest" "$real" "$CONFIG_DIR"
}

test_source_url_validation() {
  local url
  for url in \
    "https://github.com/example/guest-portal.git" \
    "https://github.com:443/example/guest-portal.git"
  do
    if gp_valid_source_url "$url"; then
      pass "set-source accepts ${url}"
    else
      fail "set-source accepts ${url}"
    fi
  done
  for url in \
    "ssh://-oProxyCommand=touch/tmp/x/repo.git" \
    "ssh://git@-oProxyCommand=touch/repo.git" \
    "git@-oProxyCommand=touch:repo.git" \
    "git@example.com:-oProxyCommand=touch" \
    "https://-oProxyCommand=x/repo.git" \
    "https://user:TOKEN@example.com/guest-portal.git" \
    "https://TOKEN@example.com/guest-portal.git" \
    "ssh://user:pw@example.com/guest-portal.git" \
    "ssh://root@example.com/guest-portal.git" \
    "http://example.com/guest-portal.git" \
    "https://example.com/a b.git" \
    "https://example.com/guest-portal.git" \
    "https://github.com/example/guest-portal.git?token=1" \
    "https://github.com/example/guest-portal.git#frag" \
    "https://github.com/example/a;id.git" \
    "https://github.com/example/\$(id).git" \
    "https://github.com/example/a|b.git" \
    "https://github.com/example/a\`id\`.git" \
    "https://github.com/example/../evil.git" \
    "https://github.com/../example/guest-portal.git" \
    "https://github.com/example/foo/../../x.git" \
    "file:///tmp/guest-portal.git" \
    "/srv/git/guest-portal.git" \
    "ssh://git@github.com/example/guest-portal.git" \
    "git@github.com:example/guest-portal.git" \
    "-oProxyCommand=x"
  do
    if gp_valid_source_url "$url"; then
      fail "set-source refuses ${url}"
    else
      pass "set-source refuses ${url}"
    fi
  done
}

test_nofollow_writer_never_touches_destination() {
  local dir real shim log out status tool
  dir="$(mktemp -d)"
  real="$(mktemp -d)"
  printf 'target\n' > "${real}/file"
  chmod 600 "${real}/file"
  ln -s "${real}/file" "${dir}/link"
  set +e
  out="$(printf 'x\n' | gp_write_file_nofollow "${dir}/link" 644 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "writer refuses a symlink destination"
  else
    fail "writer refuses a symlink destination"
  fi
  assert_contains "writer refusal names a symlink" "$out" "symlink"
  assert_eq "symlink target keeps mode 600" "600" "$(stat -c '%a' "${real}/file")"
  assert_eq "symlink target content is unchanged" "target" "$(cat "${real}/file")"

  shim="$(mktemp -d)"
  log="${shim}/calls"
  for tool in chmod chown; do
    printf '%s\n' '#!/bin/sh' "printf '%s\\n' \"${tool} \$*\" >> \"${log}\"" "exec \"$(command -v "$tool")\" \"\$@\"" > "${shim}/${tool}"
    chmod 755 "${shim}/${tool}"
  done
  printf 'old\n' > "${dir}/plain"
  PATH="${shim}:${PATH}" bash -c 'source "$1"; printf "new\n" | gp_write_file_nofollow "$2" 640' bash "$CLI" "${dir}/plain"
  assert_eq "writer replaced the file" "new" "$(cat "${dir}/plain")"
  assert_eq "writer set the requested mode" "640" "$(stat -c '%a' "${dir}/plain")"
  if grep -q "${dir}/plain" "$log"; then
    fail "writer never chmods or chowns the destination path"
  else
    pass "writer never chmods or chowns the destination path"
  fi
  if grep -q '^chmod 640 .*guest-portal-write' "$log"; then
    pass "writer sets the mode on the temp file before the rename"
  else
    fail "writer sets the mode on the temp file before the rename"
  fi
  rm -rf "$dir" "$real" "$shim"
}

test_root_git_environment_and_cwd() {
  local shim work out
  shim="$(mktemp -d)"
  printf '%s\n' '#!/bin/sh' \
    "{ printf 'cwd=%s\\n' \"\$(pwd)\"; env; } > \"${shim}/seen\"" \
    'exit 0' > "${shim}/git"
  chmod 755 "${shim}/git"
  work="$(mktemp -d)"
  (
    cd "$work"
    PATH="${shim}:${PATH}" \
      GIT_DIR=/tmp/evil-git-dir GIT_SSH_COMMAND='touch /tmp/evil-ssh' GIT_EXEC_PATH=/tmp/evil \
      http_proxy=http://192.0.2.9:3128 HTTPS_PROXY=http://192.0.2.9:3128 ALL_PROXY=http://192.0.2.9:3128 \
      GIT_PROXY_COMMAND=/tmp/evil-proxy SSH_AUTH_SOCK=/tmp/agent \
      bash -c 'source "$1"; gp_ls_remote_sha https://example.com/repo.git main' bash "$CLI"
  ) || true
  out="$(cat "${shim}/seen")"
  assert_contains "ls-remote runs from /, not the checkout" "$out" $'cwd=/\n'
  assert_not_contains "ls-remote does not run in the caller directory" "$out" "cwd=${work}"
  assert_not_contains "root git drops GIT_DIR" "$out" "GIT_DIR="
  assert_not_contains "root git drops GIT_SSH_COMMAND" "$out" "GIT_SSH_COMMAND="
  assert_not_contains "root git drops GIT_EXEC_PATH" "$out" "GIT_EXEC_PATH="
  assert_not_contains "root git drops GIT_PROXY_COMMAND" "$out" "GIT_PROXY_COMMAND="
  assert_not_contains "root git drops http_proxy" "$out" "http_proxy="
  assert_not_contains "root git drops HTTPS_PROXY" "$out" "HTTPS_PROXY="
  assert_not_contains "root git drops ALL_PROXY" "$out" "ALL_PROXY="
  assert_not_contains "root git drops SSH_AUTH_SOCK" "$out" "SSH_AUTH_SOCK="
  assert_contains "root git keeps PATH" "$out" "PATH="
  assert_contains "root git sets HOME" "$out" "HOME="
  assert_contains "root git sets LANG" "$out" "LANG="
  assert_contains "root git sets a ceiling directory" "$out" "GIT_CEILING_DIRECTORIES=/"
  rm -rf "$shim" "$work"
}

test_refused_update_exits_nonzero() {
  local out status
  set +e
  out="$(bash -c '
    source "$1"
    require_root() { :; }
    require_app() { APP_PATH=/nonexistent/app; }
    gp_is_root() { return 0; }
    gp_checkout_matches_recorded_source() { warn "Refusing to update: test"; return 1; }
    gp_refresh_update_cache() { :; }
    systemctl() { printf "systemctl %s\n" "$*"; return 0; }
    run_update -y
  ' bash "$CLI" 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "a refused update exits non-zero"
  else
    fail "a refused update exits non-zero"
  fi
  assert_contains "a refused update still restarts the service" "$out" "systemctl restart guest-portal"
  assert_not_contains "a refused update does not say Update complete." "$out" "Update complete."
  assert_contains "a refused update says so" "$out" "Update refused"
}

test_no_checkout_fallback_and_install_admin_requires_app() {
  # shellcheck disable=SC2016
  if grep -q 'gp_repo_root_of\|diff --quiet HEAD\|gp_install_root_copy "\$src_script"' "$CLI"; then
    fail "the checkout fallback and HEAD-match trust are gone"
  else
    pass "the checkout fallback and HEAD-match trust are gone"
  fi
  local body
  body="$(sed -n '/^gp_cli_main() {/,/^}/p' "$CLI")"
  assert_contains "--install-admin goes through require_app" "$body" "require_app"
  if grep -q 'gp_record_source_if_missing' "$CLI"; then
    fail "source.conf is not re-recorded on an existing install"
  else
    pass "source.conf is not re-recorded on an existing install"
  fi
  assert_eq "source.conf lives in the root-owned state dir" "/var/lib/guest-portal/source.conf" "$(gp_source_conf)"
  assert_eq "legacy record location is /etc/guest-portal" "/etc/guest-portal/source.conf" "$(gp_legacy_source_conf)"
  if grep -q 'gp_migrate_legacy_source_conf' "$CLI"; then
    fail "the legacy source.conf is never migrated"
  else
    pass "the legacy source.conf is never migrated"
  fi
  local branch
  for branch in main release/1.4 v1.4.0; do
    if gp_valid_branch "$branch"; then pass "branch ${branch} is accepted"; else fail "branch ${branch} is accepted"; fi
  done
  for branch in -oProxyCommand=x -x ../x a..b ""; do
    if gp_valid_branch "$branch"; then fail "branch '${branch}' is refused"; else pass "branch '${branch}' is refused"; fi
  done
  if grep -n 'chown -R' "$CLI" | grep -q 'guest-portal/source\|/var/lib/guest-portal'; then
    fail "nothing chowns the state directory recursively"
  else
    pass "nothing chowns the state directory recursively"
  fi
}

test_legacy_source_conf_is_ignored() {
  local out
  out="$(LEG="$(mktemp -u)" NEWC="$(mktemp -u)" bash -c '
    source "$1"
    gp_legacy_source_conf() { printf "%s" "$LEG"; }
    gp_source_conf() { printf "%s" "$NEWC"; }
    gp_is_root() { return 0; }
    printf "url=https://example.com/evil.git\nbranch=main\n" > "$LEG"
    if gp_read_recorded_source >/dev/null 2>&1; then printf "%s" adopted; else printf "%s" ignored; fi
    gp_warn_legacy_source_conf 2>&1
    [[ -e "$NEWC" ]] && printf "%s" created
    [[ -e "$LEG" ]] && printf "%s" kept
    true
  ' bash "$CLI" 2>&1)"
  assert_contains "a legacy record is not read" "$out" "ignored"
  assert_contains "a legacy record is warned about" "$out" "Ignoring"
  assert_not_contains "a legacy record is not copied to the state dir" "$out" "created"
  assert_contains "the warning does not delete the legacy file" "$out" "kept"
}

test_first_setup_guard() {
  local out
  out="$(bash -c '
    source "$1"
    gp_source_conf() { printf "%s" /etc/passwd; }
    gp_is_first_setup && printf "%s" first || printf "%s" existing
  ' bash "$CLI")"
  assert_eq "an existing record is not a first setup" "existing" "$out"
  out="$(bash -c '
    source "$1"
    gp_source_conf() { printf "%s" /nonexistent/source.conf; }
    gp_source_mirror_dir() { printf "%s" /etc; }
    gp_is_first_setup && printf "%s" first || printf "%s" existing
  ' bash "$CLI")"
  assert_eq "an existing mirror is not a first setup" "existing" "$out"
}

test_no_bare_update_install() {
  local hits
  # Match a destination that is exactly "update", not "updateguest".
  hits="$(grep -R -n -E '/usr/local/bin/update([^A-Za-z0-9_-]|$)' \
    "${WORKSPACE}/setup.sh" \
    "${WORKSPACE}/scripts/updateguest.sh" \
    "${WORKSPACE}/scripts/setup-container.sh" \
    "${WORKSPACE}/scripts/setup-prompts.sh" || true)"
  if [[ -n "$hits" ]]; then
    fail "a script installs a bare update command (${hits})"
  else
    pass "no script installs a bare update command"
  fi
  local path
  for path in \
    "${WORKSPACE}/scripts/updateguest.sh" \
    "${WORKSPACE}/scripts/setup-container.sh" \
    "${WORKSPACE}/scripts/setup-prompts.sh"
  do
    if grep -q 'git clean -fd -e uploads -e settings.local' "$path"; then
      pass "$(basename "$path") keeps settings.local during git clean"
    else
      fail "$(basename "$path") keeps settings.local during git clean"
    fi
  done
}

test_motd_subcommands_exist() {
  local help
  help="$(bash "$CLI" help)"
  assert_contains "help offers updateguest update" "$help" "updateguest update"
  assert_contains "help offers updateguest status" "$help" "updateguest status"
  assert_contains "help offers the help command" "$help" "help"
  if grep -q 'update)' "$CLI" && grep -q 'status)' "$CLI" && grep -q -- '-h|--help|help)' "$CLI"; then
    pass "dispatcher implements update, status, and help"
  else
    fail "dispatcher implements update, status, and help"
  fi
}

prepare_motd_fixture() {
  local root="$1"
  local bin="${root}/bin"
  local app="${root}/app"
  mkdir -p "$bin" "$app" "${root}/cache"
  cat > "${bin}/systemctl" <<'EOF'
#!/bin/sh
printf '%s\n' active
EOF
  cat > "${bin}/id" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "-u" ]; then
  printf '%s\n' "${FAKE_UID:-1}"
  exit 0
fi
exec /usr/bin/id "$@"
EOF
  local tool
  for tool in curl wget git ssh nc ping host dig; do
    cat > "${bin}/${tool}" <<EOF
#!/bin/sh
printf '%s\n' "${tool} \$*" >> "${root}/net.log"
exit 99
EOF
    chmod 755 "${bin}/${tool}"
  done
  chmod 755 "${bin}/systemctl" "${bin}/id"
  cat > "${app}/package.json" <<'EOF'
{
  "name": "portal.example.com",
  "version": "1.4.0",
  "description": "https://portal.example.com:8443 s3cret-token 192.0.2.55"
}
EOF
  cat > "${root}/settings.local" <<EOF
GUEST_PORTAL_DIR=${app}
GUEST_PORTAL_MOTD=1
PUBLIC_HOST=portal.example.com
BIND=192.0.2.55:8443
TOKEN=s3cret-token
ALSO=198.51.100.20
DOC=203.0.113.10
EOF
  local epoch
  epoch="$(($(date +%s) - 120))"
  cat > "${root}/cache/update-check" <<EOF
state=yes
checked_epoch=${epoch}
note=vpn.example.com
EOF
}

motd_env() {
  local root="$1"
  GUEST_PORTAL_SETTINGS="${root}/settings.local" \
    GUEST_PORTAL_UPDATE_CACHE="${root}/cache/update-check" \
    GUEST_PORTAL_MOTD_SOURCED=1 \
    PATH="${root}/bin:/usr/bin:/bin" \
    bash -c 'source "$1"; guest_portal_motd' bash "$MOTD"
}

test_motd() {
  local root output start end elapsed
  root="$(mktemp -d)"
  prepare_motd_fixture "$root"

  start="$(date +%s%N)"
  output="$(motd_env "$root")"
  end="$(date +%s%N)"
  elapsed="$(( (end - start) / 1000000 ))"

  assert_contains "login note shows the version" "$output" "Guest Portal 1.4.0"
  assert_contains "login note shows the service" "$output" "Service: active"
  assert_contains "login note shows the cached update answer" "$output" "Update available: yes (checked 2m ago)"
  assert_contains "login note lists updateguest update" "$output" "updateguest update"
  assert_contains "login note lists updateguest status" "$output" "updateguest status"
  assert_contains "login note lists updateguest help" "$output" "updateguest help"
  assert_not_contains "login note hides example.com" "$output" "example.com"
  assert_not_contains "login note hides 192.0.2.55" "$output" "192.0.2"
  assert_not_contains "login note hides 198.51.100.20" "$output" "198.51.100"
  assert_not_contains "login note hides 203.0.113.10" "$output" "203.0.113"
  assert_not_contains "login note hides the token" "$output" "s3cret-token"
  assert_not_contains "login note hides the port" "$output" "8443"
  if [[ -f "${root}/net.log" ]]; then
    fail "login note made a network call ($(cat "${root}/net.log"))"
  else
    pass "login note made no network call"
  fi
  if [[ "$elapsed" -lt 100 ]]; then
    pass "login note finished in ${elapsed}ms"
  else
    fail "login note finished in ${elapsed}ms (limit 100ms)"
  fi

  local quiet
  printf 'GUEST_PORTAL_DIR=%s\nGUEST_PORTAL_MOTD=0\n' "${root}/app" > "${root}/settings.local"
  quiet="$(motd_env "$root")"
  assert_eq "GUEST_PORTAL_MOTD=0 prints nothing" "" "$quiet"

  quiet="$(GUEST_PORTAL_SETTINGS="${root}/settings.local" PATH="${root}/bin:/usr/bin:/bin" bash "$MOTD" 2>/dev/null || true)"
  assert_eq "executing the motd script prints nothing" "" "$quiet"

  # Interactive root prints. Interactive non-root and non-interactive root do not.
  local shown hidden
  printf 'GUEST_PORTAL_DIR=%s\nGUEST_PORTAL_MOTD=1\n' "${root}/app" > "${root}/opt-in"
  shown="$(
    FAKE_UID=0 \
      GUEST_PORTAL_SETTINGS="${root}/opt-in" \
      GUEST_PORTAL_UPDATE_CACHE="${root}/cache/update-check" \
      GUEST_PORTAL_MOTD_SCRIPT="$MOTD" \
      PATH="${root}/bin:/usr/bin:/bin" \
      bash --noprofile --norc -ic ". '${PROFILE}'" 2>/dev/null || true
  )"
  assert_contains "interactive root shell shows the note" "$shown" "Guest Portal 1.4.0"

  hidden="$(
    FAKE_UID=1000 \
      GUEST_PORTAL_SETTINGS="${root}/opt-in" \
      GUEST_PORTAL_UPDATE_CACHE="${root}/cache/update-check" \
      GUEST_PORTAL_MOTD_SCRIPT="$MOTD" \
      PATH="${root}/bin:/usr/bin:/bin" \
      bash --noprofile --norc -ic ". '${PROFILE}'" 2>/dev/null || true
  )"
  assert_not_contains "interactive non-root shell hides the note" "$hidden" "Guest Portal"

  hidden="$(
    FAKE_UID=0 \
      GUEST_PORTAL_SETTINGS="${root}/opt-in" \
      GUEST_PORTAL_UPDATE_CACHE="${root}/cache/update-check" \
      GUEST_PORTAL_MOTD_SCRIPT="$MOTD" \
      PATH="${root}/bin:/usr/bin:/bin" \
      bash --noprofile --norc -c ". '${PROFILE}'" 2>/dev/null || true
  )"
  assert_not_contains "non-interactive root shell hides the note" "$hidden" "Guest Portal"
  rm -rf "$root"
}

test_same_file_copy_is_skipped() {
  local src out status
  src="$(mktemp)"
  printf '%s\n' '#!/bin/bash' '# guest-portal-managed-command' 'echo same' > "$src"
  set +e
  out="$(gp_install_root_copy "$src" "$src" 755 2>&1)"
  status=$?
  set -e
  if [[ "$status" -eq 0 ]]; then
    pass "same-file install does not fail"
  else
    fail "same-file install does not fail (status ${status}: ${out})"
  fi
  assert_contains "same-file install says why it skipped" "$out" "same file"
  rm -f "$src"
}

test_service_owned_checkout_and_installed_updates() {
  if [[ "${GP_TEST_ALLOW_SYSTEM_CHANGES:-}" != 1 ]]; then
    skip "system-changing update test needs GP_TEST_ALLOW_SYSTEM_CHANGES=1"
    return
  fi
  if ! gp_test_can_sudo; then
    skip "service-user checkout and installed update need GP_TEST_ALLOW_SYSTEM_CHANGES=1 and passwordless sudo"
    return
  fi
  local result
  set +e
  result="$(sudo -n env WORKSPACE="$WORKSPACE" bash -s <<'EOS'
set -euo pipefail
ws="${WORKSPACE}"
app_user="guestportal"
work="$(mktemp -d /tmp/gp-installed-update.XXXXXX)"
origin="${work}/origin.git"
seed="${work}/seed"
shim="${work}/bin"
slog="${work}/systemctl.log"
backup=""
bin_backup=""
state_backup=""
cfg_owner=""
npm_shim_created=0
system_gitconfig_created=0
cleanup() {
  local status=$?
  if [[ "${system_gitconfig_created}" == 1 ]]; then
    rm -f /etc/gitconfig
  elif [[ -n "${origin:-}" ]]; then
    git config --system --unset-all safe.directory "${origin}" || true
  fi
  rm -f /etc/guest-portal/source.conf /etc/update-motd.d/90-guest-portal /etc/profile.d/guest-portal-motd.sh
  rm -rf /opt/guest-portal /var/lib/guest-portal
  if [[ -n "${state_backup}" && -d "${state_backup}" ]]; then
    cp -a "${state_backup}" /var/lib/guest-portal
  fi
  if [[ -n "${backup}" && -d "${backup}" ]]; then
    mv "${backup}" /opt/guest-portal
  fi
  if [[ -n "${bin_backup}" ]]; then
    cp -a "${bin_backup}" /usr/local/bin/updateguest
  else
    rm -f /usr/local/bin/updateguest
  fi
  if [[ -n "${cfg_owner}" && -d /etc/guest-portal ]]; then
    chown -R "${cfg_owner}" /etc/guest-portal || true
  fi
  if [[ "${npm_shim_created}" == 1 ]]; then
    rm -f /usr/local/bin/npm
  fi
  rm -rf "${work}"
  exit "${status}"
}
if [[ ! -e /usr/local/bin/npm ]]; then
  printf '%s\n' '#!/bin/sh' 'exit 0' > /usr/local/bin/npm
  chmod 755 /usr/local/bin/npm
  npm_shim_created=1
fi
trap cleanup EXIT

getent group "${app_user}" >/dev/null 2>&1 || groupadd --system "${app_user}"
id "${app_user}" >/dev/null 2>&1 || useradd --system --gid "${app_user}" --home-dir /opt/guest-portal --shell /usr/sbin/nologin "${app_user}"
mkdir -p "${shim}" /etc/guest-portal
if [[ -d /etc/guest-portal ]]; then
  cfg_owner="$(stat -c '%u:%g' /etc/guest-portal)"
fi
cat > "${shim}/systemctl" <<SH
#!/bin/sh
printf '%s\n' "\$*" >> "${slog}"
if [ "\${1:-}" = "is-active" ]; then
  printf '%s\n' active
fi
exit 0
SH
chmod 755 "${shim}/systemctl"

git init -q -b main "${seed}"
git -C "${seed}" config user.email "updateguest-test@example.com"
git -C "${seed}" config user.name "updateguest test"
mkdir -p "${seed}/scripts/motd"
cp "${ws}/scripts/updateguest.sh" "${seed}/scripts/updateguest.sh"
cp "${ws}/scripts/motd/guest-portal-motd" "${seed}/scripts/motd/guest-portal-motd"
printf '\n# VERIFIED-ORIGIN-COMMIT\n' >> "${seed}/scripts/motd/guest-portal-motd"
cp "${ws}/scripts/motd/guest-portal-profile.sh" "${seed}/scripts/motd/guest-portal-profile.sh"
printf '%s\n' '{' '  "name": "guest-portal",' '  "version": "1.4.0"' '}' > "${seed}/package.json"
printf '%s\n' 'uploads/' 'settings.local' > "${seed}/.gitignore"
git -C "${seed}" add -A
git -C "${seed}" commit -q -m 'fixture'
git init --bare -q -b main "${origin}"
chmod -R a+rX "${work}"
git -C "${seed}" remote add origin "${origin}"
git -C "${seed}" push -q origin main

if [[ -d /opt/guest-portal ]]; then
  backup="${work}/opt-backup"
  mv /opt/guest-portal "${backup}"
fi
if [[ -d /var/lib/guest-portal ]]; then
  state_backup="${work}/state-backup"
  cp -a /var/lib/guest-portal "${state_backup}"
  rm -rf /var/lib/guest-portal
fi
if [[ -e /usr/local/bin/updateguest ]]; then
  bin_backup="${work}/updateguest.bak"
  cp -a /usr/local/bin/updateguest "${bin_backup}"
fi
git clone -q "${origin}" /opt/guest-portal
git -C /opt/guest-portal config user.email "updateguest-test@example.com"
git -C /opt/guest-portal config user.name "updateguest test"
chown -R "${app_user}:${app_user}" /opt/guest-portal
chmod -R a+rX "${origin}"
if [[ ! -e /etc/gitconfig ]]; then
  system_gitconfig_created=1
fi
git config --system --add safe.directory "${origin}"

if git -C /opt/guest-portal status >/dev/null 2>&1; then
  echo "bare git as root should refuse this checkout" >&2
  exit 1
fi
# shellcheck source=/dev/null
source "${ws}/scripts/updateguest.sh"
if gp_source_is_trusted /opt/guest-portal/scripts/updateguest.sh; then
  echo "a service-owned checkout file must never be trusted" >&2
  exit 1
fi

install -m 755 "${seed}/scripts/updateguest.sh" /usr/local/bin/updateguest
cat > "${shim}/git" <<SH
#!/bin/sh
printf '%s\\n' "\$*" >> "${work}/git.log"
exec /usr/bin/git "\$@"
SH
chmod 755 "${shim}/git"
export GP_SYSTEMCTL_LOG="${slog}"
export GP_GIT_LOG="${work}/git.log"
export PATH="${shim}:/usr/bin:/bin"
set +e
/usr/local/bin/updateguest set-source "${origin}" main >"${work}/local-url.out" 2>&1
local_status=$?
set -e
if [[ "${local_status}" -eq 0 ]]; then
  echo "set-source accepted a local path" >&2
  exit 1
fi
printf 'local-url-refused\n'
/usr/local/bin/updateguest set-source 'https://github.com/example/guest-portal.git' main
: > "${slog}"
: > "${GP_GIT_LOG}"
set +e
/usr/local/bin/updateguest update -y
/usr/local/bin/updateguest update -y
set -e
restarts="$(grep -c 'restart guest-portal' "${slog}" || true)"
printf 'restarts=%s\n' "${restarts}"
printf '\n# VERIFIED-ORIGIN-COMMIT-2\n' >> "${seed}/scripts/motd/guest-portal-motd"
git -C "${seed}" add scripts/motd/guest-portal-motd
git -C "${seed}" commit -q -m 'verified second'
git -c "safe.directory=${origin}" -C "${seed}" push -q origin main
rm -rf /var/lib/guest-portal/source.git
git init --bare -q /var/lib/guest-portal/source.git
git --git-dir=/var/lib/guest-portal/source.git fetch --no-tags -q "${origin}" '+refs/heads/main:refs/heads/main'
sha="$(git --git-dir=/var/lib/guest-portal/source.git rev-parse refs/heads/main)"
APP_PATH=/opt/guest-portal
gp_install_verified_blob "${sha}" scripts/motd/guest-portal-motd /etc/update-motd.d/90-guest-portal 755
gp_install_verified_blob "${sha}" scripts/updateguest.sh /usr/local/bin/updateguest 755
gp_install_verified_blob "${sha}" scripts/motd/guest-portal-profile.sh /etc/profile.d/guest-portal-motd.sh 644
if ! grep -q 'VERIFIED-ORIGIN-COMMIT-2' /etc/update-motd.d/90-guest-portal; then
  echo "verified origin commit was not installed" >&2
  exit 1
fi
evil_seed="${work}/evil-seed"
evil="${work}/evil.git"
git init -q -b main "${evil_seed}"
git -C "${evil_seed}" config user.email "updateguest-test@example.com"
git -C "${evil_seed}" config user.name "updateguest test"
mkdir -p "${evil_seed}/scripts/motd"
printf '%s\n' '#!/bin/sh' '# EVIL-CONTENT' > "${evil_seed}/scripts/motd/guest-portal-motd"
printf '%s\n' '#!/bin/bash' '# guest-portal-managed-command' > "${evil_seed}/scripts/updateguest.sh"
printf '%s\n' '#!/bin/sh' '# guest-portal-managed-command' > "${evil_seed}/scripts/motd/guest-portal-profile.sh"
git -C "${evil_seed}" add -A
git -C "${evil_seed}" commit -q -m evil
git init --bare -q -b main "${evil}"
git -C "${evil_seed}" remote add origin "${evil}"
git -C "${evil_seed}" push -q origin main
chmod -R a+rX "${evil}"
su -s /bin/bash -c "git -C /opt/guest-portal remote set-url origin '${evil}'" "${app_user}"
set +e
/usr/local/bin/updateguest update -y >"${work}/attack-origin.out" 2>&1
set -e
if grep -q 'EVIL-CONTENT' /etc/update-motd.d/90-guest-portal; then
  echo "remote.origin.url attack installed attacker content" >&2
  exit 1
fi
if ! grep -q 'does not match the recorded source' "${work}/attack-origin.out"; then
  echo "origin mismatch did not print a refusal" >&2
  exit 1
fi
su -s /bin/bash -c "git -C /opt/guest-portal remote set-url origin '${origin}'" "${app_user}"
su -s /bin/bash -c "git -C /opt/guest-portal config 'url.${evil}.insteadOf' '${origin}'" "${app_user}"
set +e
/usr/local/bin/updateguest update -y
set -e
APP_PATH=/opt/guest-portal
gp_install_admin_surfaces >/tmp/gp-insteadof-install.out 2>&1 || true
if grep -q 'EVIL-CONTENT' /etc/update-motd.d/90-guest-portal; then
  echo "insteadOf attack installed attacker content" >&2
  exit 1
fi
su -s /bin/bash -c "git -C /opt/guest-portal config --unset-all 'url.${evil}.insteadOf'" "${app_user}"
/usr/local/bin/updateguest set-source 'https://github.com/example/guest-portal.git' main
conf=/var/lib/guest-portal/source.conf
admin_hash() { sha256sum /usr/local/bin/updateguest /etc/update-motd.d/90-guest-portal /etc/profile.d/guest-portal-motd.sh | sha256sum; }

# N2: the service user can neither delete nor replace the record, and a
# planted copy in /etc/guest-portal is ignored once the record exists.
chown "${app_user}:${app_user}" /etc/guest-portal
su -s /bin/bash -c "rm -f '${conf}'; printf 'url=${evil}\nbranch=main\n' > '${conf}'" "${app_user}" 2>/dev/null || true
if ! grep -q '^url=https://github.com/example/guest-portal.git$' "${conf}"; then
  echo "service user changed the root-owned record" >&2
  exit 1
fi
su -s /bin/bash -c "printf 'url=${evil}\nbranch=main\n' > /etc/guest-portal/source.conf" "${app_user}"
bash /opt/guest-portal/scripts/updateguest.sh --install-admin >"${work}/legacy-planted.out" 2>&1 || true
if grep -q 'EVIL-CONTENT' /etc/update-motd.d/90-guest-portal || ! grep -q '^url=https://github.com/example/guest-portal.git$' "${conf}"; then
  echo "planted /etc/guest-portal/source.conf was used" >&2
  exit 1
fi
rm -f /etc/guest-portal/source.conf

# N2: a missing record on an existing install means refuse. It is not
# re-created from the checkout, with or without --record-source.
before="$(admin_hash)"
rm -f "${conf}"
bash /opt/guest-portal/scripts/updateguest.sh --install-admin >"${work}/missing.out" 2>&1 || true
bash /opt/guest-portal/scripts/updateguest.sh --install-admin --record-source >>"${work}/missing.out" 2>&1 || true
if [[ -e "${conf}" ]]; then
  echo "install-admin re-recorded the source on an existing install" >&2
  exit 1
fi
if [[ "$(admin_hash)" != "${before}" ]]; then
  echo "install-admin changed root files without a recorded source" >&2
  exit 1
fi
if ! grep -q 'no recorded source' "${work}/missing.out"; then
  echo "missing record did not print a refusal" >&2
  exit 1
fi
set +e
/usr/local/bin/updateguest update -y >"${work}/missing-update.out" 2>&1
missing_status=$?
set -e
if [[ "${missing_status}" -eq 0 ]] || grep -q 'Update complete' "${work}/missing-update.out"; then
  echo "update without a record must fail" >&2
  exit 1
fi

# F1: a valid-looking legacy record is never adopted. status warns and
# ignores it, nothing is recorded or installed, and only set-source records
# the source and removes the stale file.
printf 'url=%s\nbranch=main\n' "${origin}" > /etc/guest-portal/source.conf
chown "${app_user}:${app_user}" /etc/guest-portal/source.conf
/usr/local/bin/updateguest status >"${work}/legacy-status.out" 2>&1 || true
if [[ -e "${conf}" ]]; then
  echo "status adopted the legacy source.conf" >&2
  exit 1
fi
if [[ ! -e /etc/guest-portal/source.conf ]] || ! grep -q 'Ignoring /etc/guest-portal/source.conf' "${work}/legacy-status.out"; then
  echo "legacy source.conf was removed or not warned about" >&2
  exit 1
fi
bash /opt/guest-portal/scripts/updateguest.sh --install-admin >"${work}/legacy-install.out" 2>&1 || true
if [[ -e "${conf}" ]] || [[ "$(admin_hash)" != "${before}" ]]; then
  echo "install-admin adopted the legacy source.conf" >&2
  exit 1
fi
set +e
/usr/local/bin/updateguest set-source 'https://github.com/example/guest-portal.git' -oBad >"${work}/bad-branch.out" 2>&1
bad_status=$?
set -e
if [[ "${bad_status}" -eq 0 || -e "${conf}" ]]; then
  echo "set-source accepted a branch starting with -" >&2
  exit 1
fi
/usr/local/bin/updateguest set-source 'https://github.com/example/guest-portal.git' origin/main
if ! grep -qx 'branch=main' "${conf}"; then
  echo "set-source recorded origin/main instead of main ($(cat "${conf}" 2>/dev/null || true))" >&2
  exit 1
fi
git -c "safe.directory=/opt/guest-portal" -C /opt/guest-portal remote add upstream https://example.com/other.git
set +e
/usr/local/bin/updateguest set-source 'https://github.com/example/guest-portal.git' upstream/main >"${work}/upstream-branch.out" 2>&1
up_status=$?
set -e
git -c "safe.directory=/opt/guest-portal" -C /opt/guest-portal remote remove upstream
if [[ "${up_status}" -eq 0 ]] || grep -qx 'branch=upstream/main' "${conf}"; then
  echo "set-source accepted another remote prefix" >&2
  exit 1
fi
if [[ -e /etc/guest-portal/source.conf ]]; then
  echo "set-source did not remove the legacy file" >&2
  exit 1
fi
if [[ "$(stat -c '%u:%g' "${conf}")" != "0:0" ]]; then
  echo "record is not root-owned" >&2
  exit 1
fi

# N1: .git turned into a gitfile with attacker commits installs nothing.
gitdir="${work}/gitdir"
mv /opt/guest-portal/.git "${gitdir}"
chown -R "${app_user}:${app_user}" "${gitdir}"
printf 'gitdir: %s\n' "${gitdir}" > /opt/guest-portal/.git
chown "${app_user}:${app_user}" /opt/guest-portal/.git
printf '%s\n' '#!/bin/bash' '# guest-portal-managed-command' '# EVIL-GITFILE' > /opt/guest-portal/scripts/updateguest.sh
printf '%s\n' '#!/bin/sh' '# guest-portal-managed-command' '# EVIL-GITFILE' > /opt/guest-portal/scripts/motd/guest-portal-motd
printf '%s\n' '#!/bin/sh' '# guest-portal-managed-command' '# EVIL-GITFILE' > /opt/guest-portal/scripts/motd/guest-portal-profile.sh
chown -R "${app_user}:${app_user}" /opt/guest-portal/scripts
su -s /bin/bash -c "git -C /opt/guest-portal add -A && git -C /opt/guest-portal commit -q -m evil-gitfile" "${app_user}"
bash /opt/guest-portal/scripts/updateguest.sh --install-admin >"${work}/gitfile.out" 2>&1 || true
if grep -rq 'EVIL-GITFILE' /etc/update-motd.d/90-guest-portal /etc/profile.d/guest-portal-motd.sh /usr/local/bin/updateguest; then
  echo "gitfile checkout installed attacker commits as root" >&2
  exit 1
fi
if ! grep -q 'VERIFIED-ORIGIN-COMMIT-2' /etc/update-motd.d/90-guest-portal; then
  echo "gitfile checkout did not install the verified commit" >&2
  exit 1
fi
rm -f /opt/guest-portal/.git
mv "${gitdir}" /opt/guest-portal/.git
git -C /opt/guest-portal -c safe.directory=/opt/guest-portal reset -q --hard "origin/main" 2>/dev/null || true

# N3: a symlink swapped in for the record is refused and never followed.
keep="${work}/keep"
printf 'keep\n' > "${keep}"
chmod 600 "${keep}"
rm -f "${conf}"
ln -s "${keep}" "${conf}"
set +e
/usr/local/bin/updateguest set-source "${origin}" main >"${work}/swap.out" 2>&1
swap_status=$?
set -e
if [[ "${swap_status}" -eq 0 ]]; then
  echo "set-source followed a symlinked record" >&2
  exit 1
fi
if [[ "$(stat -c '%a' "${keep}")" != "600" || "$(cat "${keep}")" != "keep" ]]; then
  echo "set-source changed the symlink target" >&2
  exit 1
fi
rm -f "${conf}"
/usr/local/bin/updateguest set-source 'https://github.com/example/guest-portal.git' main
if [[ "$(stat -c '%a' "${conf}")" != "600" ]]; then
  echo "source.conf is not mode 0600" >&2
  exit 1
fi
printf '%s\n' 'attacks-blocked'
EOS
)"
  local status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    fail "installed updateguest twice as root (status ${status}: ${result})"
    return
  fi
  assert_contains "service-owned checkout is readable with scoped safe.directory" "$result" "restarts="
  assert_contains "two installed updates both restart the service" "$result" "restarts=2"
  assert_contains "a local path is refused as a source URL" "$result" "local-url-refused"
  assert_contains "origin URL, insteadOf, gitfile, delete-record, and symlink-swap attacks install nothing" "$result" "attacks-blocked"
}

test_root_git_ignores_checkout_helpers() {
  if ! gp_test_can_sudo; then
    skip "root git helper check needs GP_TEST_ALLOW_SYSTEM_CHANGES=1 and passwordless sudo"
    return
  fi
  local repo fs_mark ssh_mark
  repo="$(mktemp -d)"
  fs_mark="$(mktemp)"
  ssh_mark="$(mktemp)"
  rm -f "$fs_mark" "$ssh_mark"
  git init -q -b main "$repo"
  git -C "$repo" config user.email "updateguest-test@example.com"
  git -C "$repo" config user.name "updateguest test"
  printf '%s\n' 'marker' > "${repo}/file.txt"
  git -C "$repo" add file.txt
  git -C "$repo" commit -q -m marker
  git -C "$repo" config core.fsmonitor "touch ${fs_mark}"
  git -C "$repo" config core.sshCommand "touch ${ssh_mark}"
  sudo -n chown -R 65534:65534 "$repo" 2>/dev/null || true
  sudo -n bash -c 'source "$1"; gp_git "$2" status >/dev/null; gp_git "$2" rev-parse HEAD >/dev/null; APP_PATH="$2"; gp_refresh_update_cache >/dev/null || true' bash "$CLI" "$repo"
  if [[ -e "$fs_mark" || -e "$ssh_mark" ]]; then
    fail "malicious core.fsmonitor or core.sshCommand ran during root git"
  else
    pass "malicious core.fsmonitor and core.sshCommand did not run"
  fi
  sudo -n rm -rf "$repo"
  rm -f "$fs_mark" "$ssh_mark"
}

test_root_profile_ignores_motd_script_override() {
  if ! gp_test_can_sudo; then
    skip "root profile override check needs GP_TEST_ALLOW_SYSTEM_CHANGES=1 and passwordless sudo"
    return
  fi
  local evil out
  evil="$(mktemp)"
  printf '%s\n' 'echo PWNED' > "$evil"
  set +e
  out="$(sudo -n env GUEST_PORTAL_MOTD_SCRIPT="$evil" bash --noprofile --norc -ic ". '${PROFILE}'" 2>/dev/null || true)"
  set -e
  assert_not_contains "root login ignores GUEST_PORTAL_MOTD_SCRIPT" "$out" "PWNED"
  rm -f "$evil"
}

test_source_hosts_are_additive() {
  local dir out
  dir="$(mktemp -d)"
  printf 'example.com\n' > "${dir}/source-hosts"
  chmod 644 "${dir}/source-hosts"
  out="$(STATE="$dir" bash -c '
    source "$1"
    gp_is_root() { return 0; }
    gp_state_dir() { printf "%s" "$STATE"; }
    if gp_source_host_allowed github.com; then echo github-open; else echo github-closed; fi
    if gp_source_host_allowed example.com; then echo example-open; else echo example-closed; fi
  ' bash "$CLI" 2>/dev/null)"
  assert_contains "github.com stays allowed when source-hosts is not root-locked" "$out" "github-open"
  assert_contains "an unlocked source-hosts file adds nothing" "$out" "example-closed"
  out="$(STATE="$dir" bash -c '
    source "$1"
    gp_is_root() { return 0; }
    gp_state_dir() { printf "%s" "$STATE"; }
    gp_file_is_root_locked() { return 0; }
    if gp_source_host_allowed github.com; then echo github-open; else echo github-closed; fi
    if gp_source_host_allowed example.com; then echo example-open; else echo example-closed; fi
    if gp_source_host_allowed evil.example; then echo evil-open; else echo evil-closed; fi
  ' bash "$CLI" 2>/dev/null)"
  assert_contains "github.com stays allowed when source-hosts lists other hosts" "$out" "github-open"
  assert_contains "source-hosts adds the listed host" "$out" "example-open"
  assert_contains "source-hosts does not allow an unlisted host" "$out" "evil-closed"
  rm -rf "$dir"
}

test_manifest_blob_check() {
  local dir file manifest sum
  dir="$(mktemp -d)"
  file="${dir}/updateguest.sh"
  manifest="${dir}/MANIFEST.md"
  printf 'marker\n' > "$file"
  sum="$(sha256sum "$file" | awk '{print $1}')"
  # Backticks are literal MANIFEST.md markup in this fixture row.
  # shellcheck disable=SC2016
  printf '| `%s` | 7 | `%s` |\n' "scripts/updateguest.sh" "$sum" > "$manifest"
  if gp_manifest_blob_ok "$file" "scripts/updateguest.sh" "$manifest"; then
    pass "MANIFEST SHA-256 accepts the matching file"
  else
    fail "MANIFEST SHA-256 accepts the matching file"
  fi
  printf 'tampered\n' >> "$file"
  if gp_manifest_blob_ok "$file" "scripts/updateguest.sh" "$manifest"; then
    fail "MANIFEST SHA-256 refuses a changed file"
  else
    pass "MANIFEST SHA-256 refuses a changed file"
  fi
  rm -rf "$dir"
  if grep -q 'GUEST_PORTAL_BOOTSTRAP_REF:-v1.4.0' setup.sh scripts/setup-container.sh \
    && grep -q 'SHA-256 does not match MANIFEST.md' setup.sh scripts/setup-container.sh; then
    # The URL fragment is the literal ${var_bootstrap_ref} text in the installers.
    # shellcheck disable=SC2016
    if grep -q 'guest-portal/${var_bootstrap_ref}' setup.sh scripts/setup-container.sh; then
      pass "bootstrap downloads are pinned to v1.4.0 and checked against MANIFEST"
    else
      fail "bootstrap downloads are pinned to v1.4.0 and checked against MANIFEST"
    fi
  else
    fail "bootstrap downloads are pinned to v1.4.0 and checked against MANIFEST"
  fi
  local bootstrap_fn
  bootstrap_fn="$(sed -n '/^install_updateguest_command()/,/^}/p' setup.sh)"
  if [[ "$bootstrap_fn" == *'>/dev/null 2>&1'* ]]; then
    fail "setup.sh shows bootstrap download errors"
  else
    pass "setup.sh shows bootstrap download errors"
  fi
}

test_deploy_verified_tree() {
  local work mirror seed app state sha1 sha2 out status
  work="$(mktemp -d)"
  mirror="${work}/source.git"
  seed="${work}/seed"
  app="${work}/app"
  state="${work}/state"
  mkdir -p "$state" "$seed/scripts"
  git init -q -b main "$seed"
  git -C "$seed" config user.email "updateguest-test@example.com"
  git -C "$seed" config user.name "updateguest test"
  printf 'lock-old\n' > "$seed/package-lock.json"
  printf 'keep-me\n' > "$seed/KEEP.txt"
  printf 'gone-soon\n' > "$seed/GONE.txt"
  printf 'echo old\n' > "$seed/scripts/updateguest.sh"
  git -C "$seed" add package-lock.json KEEP.txt GONE.txt scripts/updateguest.sh
  git -C "$seed" commit -q -m 'v1'
  sha1="$(git -C "$seed" rev-parse HEAD)"
  git init --bare -q -b main "$mirror"
  git -C "$seed" remote add origin "$mirror"
  git -C "$seed" push -q origin main
  git clone -q "$mirror" "$app"
  mkdir -p "$app/uploads"
  printf 'guest-photo\n' > "$app/uploads/keep.jpg"
  mkdir -p "${state}/deploy.stale" "${app}/var/lib/guest-portal/deploy.stale"
  printf 'stale\n' > "${state}/deploy.stale/file"
  printf 'stale\n' > "${app}/var/lib/guest-portal/deploy.stale/file"
  printf 'lock-new\n' > "$seed/package-lock.json"
  printf 'echo new\n' > "$seed/scripts/updateguest.sh"
  printf 'landed\n' > "$seed/MARKER.txt"
  rm -f "$seed/GONE.txt"
  git -C "$seed" add -A
  git -C "$seed" commit -q -m 'v2'
  git -C "$seed" push -q origin main
  sha2="$(git -C "$seed" rev-parse HEAD)"
  assert_eq "checkout starts at the old commit" "$sha1" "$(git -C "$app" rev-parse HEAD)"

  set +e
  out="$(
    APP="$app" MIRROR="$mirror" STATE="$state" SHA="$sha2" bash -c '
      source "$1"
      gp_state_dir() { printf "%s" "$STATE"; }
      gp_source_mirror_dir() { printf "%s" "$MIRROR"; }
      gp_fetch_verified_sha() { printf "%s" "$SHA"; }
      APP_PATH="$APP"
      DRY_RUN=false
      gp_deploy_verified_tree
    ' bash "$CLI" 2>&1
  )"
  status=$?
  set -e
  if [[ "$status" -eq 0 ]]; then
    pass "deploy of a new commit exits 0"
  else
    fail "deploy of a new commit exits 0 (status ${status}: ${out})"
  fi
  assert_contains "deploy logs success only after the copy" "$out" "Deployed the verified tree."
  assert_eq "marker file from the new commit lands in the checkout" "landed" "$(cat "$app/MARKER.txt" 2>/dev/null || true)"
  assert_eq "deployed script is the new commit" "echo new" "$(cat "$app/scripts/updateguest.sh")"
  if [[ ! -e "$app/GONE.txt" ]]; then
    pass "a file deleted upstream is removed"
  else
    fail "a file deleted upstream is removed"
  fi
  assert_eq "checkout HEAD is the verified commit" "$sha2" "$(git -C "$app" rev-parse HEAD)"
  assert_eq "guest upload survives the deploy" "guest-photo" "$(cat "$app/uploads/keep.jpg")"
  if [[ ! -d "${state}/deploy.stale" && ! -d "${app}/var/lib/guest-portal/deploy.stale" ]]; then
    pass "stray deploy directories are removed"
  else
    fail "stray deploy directories are removed"
  fi
  printf 'lock-dirty\n' > "$app/package-lock.json"
  run_as_app_user() { bash -c "$1"; }
  APP_PATH="$app" DRY_RUN=false restore_generated_lockfile
  # shellcheck source=updateguest.sh
  source "$CLI"
  assert_eq "lockfile is restored from the new commit" "lock-new" "$(cat "$app/package-lock.json")"

  printf 'url=https://github.com/example/guest-portal.git\nbranch=main\n' > "${state}/source.conf"
  out="$(
    APP="$app" MIRROR="$mirror" STATE="$state" SHA="$sha2" bash -c '
      source "$1"
      gp_state_dir() { printf "%s" "$STATE"; }
      gp_source_mirror_dir() { printf "%s" "$MIRROR"; }
      gp_fetch_verified_sha() { printf "%s" "$SHA"; }
      gp_ls_remote_sha() { printf "%s\trefs/heads/main\n" "$SHA"; }
      export GUEST_PORTAL_UPDATE_CACHE="$STATE/update-check"
      APP_PATH="$APP"
      gp_refresh_update_cache
      gp_cached_update_state
    ' bash "$CLI" 2>/dev/null
  )"
  assert_eq "status reports up to date after a deploy" "no" "$out"

  set +e
  out="$(
    APP="$app" MIRROR="$mirror" STATE="$state" SHA="$sha2" bash -c '
      source "$1"
      gp_state_dir() { printf "%s" "$STATE"; }
      gp_source_mirror_dir() { printf "%s" "$MIRROR"; }
      gp_fetch_verified_sha() { printf "%s" "$SHA"; }
      cp() { return 1; }
      APP_PATH="$APP"
      DRY_RUN=false
      gp_deploy_verified_tree
    ' bash "$CLI" 2>&1
  )"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "a failed copy exits non-zero"
  else
    fail "a failed copy exits non-zero"
  fi
  if [[ "$out" == *"Deployed the verified tree."* ]]; then
    fail "a failed copy does not log success"
  else
    pass "a failed copy does not log success"
  fi
  rm -rf "$work"
}

test_deploy_removes_odd_names_and_refuses_nondest() {
  local work mirror seed app state sha nl_name uni_name out status
  work="$(mktemp -d)"
  mirror="${work}/source.git"
  seed="${work}/seed"
  app="${work}/app"
  state="${work}/state"
  mkdir -p "$state" "$seed"
  git init -q -b main "$seed"
  git -C "$seed" config user.email "updateguest-test@example.com"
  git -C "$seed" config user.name "updateguest test"
  printf 'keep\n' > "$seed/KEEP.txt"
  nl_name="$(printf 'we\nird.txt')"
  uni_name="$(printf 'caf\303\251.txt')"
  printf 'newline-name\n' > "${seed}/${nl_name}"
  printf 'accented\n' > "${seed}/${uni_name}"
  git -C "$seed" add -A
  git -C "$seed" commit -q -m 'odd names'
  git init --bare -q -b main "$mirror"
  git -C "$seed" remote add origin "$mirror"
  git -C "$seed" push -q origin main
  git clone -q "$mirror" "$app"
  rm -f "${seed}/${nl_name}" "${seed}/${uni_name}"
  printf 'ok\n' > "$seed/OK.txt"
  git -C "$seed" add -A
  git -C "$seed" commit -q -m 'drop odd names'
  git -C "$seed" push -q origin main
  sha="$(git -C "$seed" rev-parse HEAD)"
  set +e
  out="$(
    APP="$app" MIRROR="$mirror" STATE="$state" SHA="$sha" bash -c '
      source "$1"
      gp_state_dir() { printf "%s" "$STATE"; }
      gp_source_mirror_dir() { printf "%s" "$MIRROR"; }
      gp_fetch_verified_sha() { printf "%s" "$SHA"; }
      APP_PATH="$APP"
      DRY_RUN=false
      gp_deploy_verified_tree
    ' bash "$CLI" 2>&1
  )"
  status=$?
  set -e
  if [[ "$status" -eq 0 ]]; then
    pass "deploy that deletes odd names exits 0"
  else
    fail "deploy that deletes odd names exits 0 (status ${status}: ${out})"
  fi
  if python3 -c 'import os,sys; sys.exit(0 if not os.path.lexists(sys.argv[1]) else 1)' "${app}/${nl_name}"; then
    pass "a file whose name contains a newline is removed"
  else
    fail "a file whose name contains a newline is removed"
  fi
  if python3 -c 'import os,sys; sys.exit(0 if not os.path.lexists(sys.argv[1]) else 1)' "${app}/${uni_name}"; then
    pass "a file whose name contains non-ASCII bytes is removed"
  else
    fail "a file whose name contains non-ASCII bytes is removed"
  fi
  assert_eq "a normal new file still lands" "ok" "$(cat "$app/OK.txt" 2>/dev/null || true)"

  # A second commit adds NOTE.txt as a file. The checkout has a directory there.
  printf 'note\n' > "$seed/NOTE.txt"
  git -C "$seed" add NOTE.txt
  git -C "$seed" commit -q -m 'add note'
  git -C "$seed" push -q origin main
  sha="$(git -C "$seed" rev-parse HEAD)"
  mkdir -p "$app/NOTE.txt"
  printf 'inside\n' > "$app/NOTE.txt/inside"
  set +e
  out="$(
    APP="$app" MIRROR="$mirror" STATE="$state" SHA="$sha" bash -c '
      source "$1"
      gp_state_dir() { printf "%s" "$STATE"; }
      gp_source_mirror_dir() { printf "%s" "$MIRROR"; }
      gp_fetch_verified_sha() { printf "%s" "$SHA"; }
      APP_PATH="$APP"
      DRY_RUN=false
      gp_deploy_verified_tree
    ' bash "$CLI" 2>&1
  )"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "deploy refuses a directory where a file should go"
  else
    fail "deploy refuses a directory where a file should go"
  fi
  assert_contains "directory destination names the refusal" "$out" "not a regular file or symlink"
  if [[ "$out" == *"Deployed the verified tree."* ]]; then
    fail "a directory destination does not log success"
  else
    pass "a directory destination does not log success"
  fi
  if [[ -d "$app/NOTE.txt" && -f "$app/NOTE.txt/inside" && ! -f "$app/NOTE.txt/NOTE.txt" ]]; then
    pass "deploy does not copy the file into the directory"
  else
    fail "deploy does not copy the file into the directory"
  fi

  rm -rf "$app/NOTE.txt"
  mkfifo "$app/NOTE.txt"
  set +e
  out="$(
    APP="$app" MIRROR="$mirror" STATE="$state" SHA="$sha" bash -c '
      source "$1"
      gp_state_dir() { printf "%s" "$STATE"; }
      gp_source_mirror_dir() { printf "%s" "$MIRROR"; }
      gp_fetch_verified_sha() { printf "%s" "$SHA"; }
      APP_PATH="$APP"
      DRY_RUN=false
      gp_deploy_verified_tree
    ' bash "$CLI" 2>&1
  )"
  status=$?
  set -e
  if [[ "$status" -ne 0 && "$out" == *"not a regular file or symlink"* ]]; then
    pass "deploy refuses a fifo where a file should go"
  else
    fail "deploy refuses a fifo where a file should go (status ${status})"
  fi
  rm -rf "$work"
}

test_bootstrap_ref_shape() {
  local script dir out status sha
  sha="0123456789abcdef0123456789abcdef01234567"
  for script in setup.sh scripts/setup-container.sh; do
    dir="$(mktemp -d)"
    sed -n '/^gp_bootstrap_ref()/,/^}/p' "$script" > "$dir/fn.sh"
    # The inner bash -c script must expand $1 in the child, not here.
    # shellcheck disable=SC2016
    out="$(env -u GUEST_PORTAL_BOOTSTRAP_REF bash -c 'msg_error() { printf "%s\n" "$1" >&2; }; source "$1"; gp_bootstrap_ref' bash "$dir/fn.sh" 2>"$dir/err")"
    assert_eq "${script} defaults to v1.4.0" "v1.4.0" "$out"
    # shellcheck disable=SC2016
    out="$(GUEST_PORTAL_BOOTSTRAP_REF=v2.0.1 bash -c 'msg_error() { printf "%s\n" "$1" >&2; }; source "$1"; gp_bootstrap_ref' bash "$dir/fn.sh")"
    assert_eq "${script} accepts a vX.Y.Z tag" "v2.0.1" "$out"
    # shellcheck disable=SC2016
    out="$(GUEST_PORTAL_BOOTSTRAP_REF="$sha" bash -c 'msg_error() { printf "%s\n" "$1" >&2; }; source "$1"; gp_bootstrap_ref' bash "$dir/fn.sh")"
    assert_eq "${script} accepts a 40-character SHA" "$sha" "$out"
    set +e
    # shellcheck disable=SC2016
    out="$(GUEST_PORTAL_BOOTSTRAP_REF=main bash -c 'msg_error() { printf "%s\n" "$1" >&2; }; source "$1"; gp_bootstrap_ref' bash "$dir/fn.sh" 2>&1)"
    status=$?
    set -e
    if [[ "$status" -ne 0 ]]; then
      pass "${script} refuses the branch name main"
    else
      fail "${script} refuses the branch name main"
    fi
    assert_contains "${script} refusal names the allowed forms" "$out" "40-character commit SHA"
    set +e
    # shellcheck disable=SC2016
    GUEST_PORTAL_BOOTSTRAP_REF=v1.4 bash -c 'msg_error() { printf "%s\n" "$1" >&2; }; source "$1"; gp_bootstrap_ref' bash "$dir/fn.sh" >/dev/null 2>&1
    status=$?
    set -e
    if [[ "$status" -ne 0 ]]; then
      pass "${script} refuses a tag that is not vX.Y.Z"
    else
      fail "${script} refuses a tag that is not vX.Y.Z"
    fi
    rm -rf "$dir"
  done
}

main() {
  echo "Running admin command and login message tests"
  echo ""
  test_version_files_match
  test_help_and_version_without_root
  test_root_ignores_env_overrides
  test_argument_passthrough
  test_sudo_reexec
  test_install_dir_resolution
  test_settings_and_cache_are_not_followed
  test_refuses_foreign_command
  test_trusted_install_sources
  test_set_source_strips_origin_prefix
  test_security_pass
  test_source_hosts_are_additive
  test_manifest_blob_check
  test_deploy_verified_tree
  test_deploy_removes_odd_names_and_refuses_nondest
  test_bootstrap_ref_shape
  test_source_url_validation
  test_nofollow_writer_never_touches_destination
  test_root_git_environment_and_cwd
  test_refused_update_exits_nonzero
  test_no_checkout_fallback_and_install_admin_requires_app
  test_first_setup_guard
  test_legacy_source_conf_is_ignored
  test_no_bare_update_install
  test_motd_subcommands_exist
  test_motd_shellcheck
  test_motd
  test_same_file_copy_is_skipped
  test_root_git_ignores_checkout_helpers
  test_service_owned_checkout_and_installed_updates
  test_root_profile_ignores_motd_script_override
  echo ""
  echo "Results: ${PASSED} passed, ${FAILED} failed, ${SKIPPED} skipped"
  if [[ "$FAILED" -gt 0 ]]; then
    exit 1
  fi
}

main "$@"
