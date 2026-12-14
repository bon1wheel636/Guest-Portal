#!/usr/bin/env bash
# Admin command and login-message tests. No root, no network, no running server.
# Usage: bash scripts/test-admin-cli.sh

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

# shellcheck source=/dev/null
source "$CLI"

test_version_files_match() {
  local pkg script
  pkg="$(sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "${WORKSPACE}/package.json" | head -n 1)"
  script="$(sed -n 's/^GUEST_PORTAL_VERSION="\([^"]*\)".*/\1/p' "$CLI" | head -n 1)"
  assert_eq "package.json version is 1.4.0" "1.4.0" "$pkg"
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
  assert_contains "version prints the fallback" "$version" "updateguest 1.4.0"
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
  if sudo -n true >/dev/null 2>&1; then
    local got cache_path
    got="$(sudo -n env GUEST_PORTAL_DEFAULT_DIR=/tmp/should-not-stick GUEST_PORTAL_SETTINGS=/tmp/no-such-settings bash -c 'source "$1"; gp_configured_install_dir' bash "$CLI")"
    assert_eq "root ignores install-dir env overrides" "/opt/guest-portal" "$got"
    cache_path="$(sudo -n env GUEST_PORTAL_UPDATE_CACHE=/tmp/should-not-stick bash -c 'source "$1"; gp_update_cache_file' bash "$CLI")"
    assert_eq "root ignores update-cache env override" "/var/cache/guest-portal/update-check" "$cache_path"
    local motd_cache
    motd_cache="$(sudo -n env GUEST_PORTAL_UPDATE_CACHE=/tmp/should-not-stick GUEST_PORTAL_MOTD_SOURCED=1 bash -c 'source "$1"; guest_portal_motd_cache_file' bash "$MOTD")"
    assert_eq "root login note ignores update-cache env override" "/var/cache/guest-portal/update-check" "$motd_cache"
  else
    skip "root env-override checks need passwordless sudo (sudo -n true)"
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
  if sudo -n true >/dev/null 2>&1; then
    sudo -n bash -c 'source "$1"; gp_ensure_settings_local "$2"' bash "$CLI" "$real"
    owner="$(stat -c '%u:%g' "${real}/settings.local")"
    assert_eq "settings.local is root-owned" "0:0" "$owner"
    mode="$(stat -c '%a' "${real}/settings.local")"
    if [[ $((8#$mode & 022)) -eq 0 ]]; then
      pass "root-owned settings.local stays not group- or other-writable (${mode})"
    else
      fail "root-owned settings.local stays not group- or other-writable (${mode})"
    fi
  else
    skip "root ownership check needs passwordless sudo (sudo -n true)"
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
    pass "a clean git HEAD file is trusted"
  else
    fail "a clean git HEAD file is trusted"
  fi
  gp_install_root_copy "$repo/scripts/updateguest.sh" "${dest}/updateguest" 755
  assert_contains "clean source is installed" "$(cat "${dest}/updateguest")" "guest-portal-managed-command"

  printf '%s\n' 'echo replaced' >> "$repo/scripts/updateguest.sh"
  if gp_source_is_trusted "$repo/scripts/updateguest.sh"; then
    fail "a modified checkout file is not trusted"
  else
    pass "a modified checkout file is not trusted"
  fi
  set +e
  out="$(gp_install_root_copy "$repo/scripts/updateguest.sh" "${dest}/rejected" 755 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "modified source is refused"
  else
    fail "modified source is refused"
  fi
  assert_contains "refusal says the source does not match git HEAD" "$out" "does not match git HEAD"
  if [[ -e "${dest}/rejected" ]]; then
    fail "refused install did not create the destination"
  else
    pass "refused install did not create the destination"
  fi

  local untracked
  untracked="${repo}/scripts/motd/extra.sh"
  printf '%s\n' '#!/bin/sh' 'echo extra' > "$untracked"
  chmod 666 "$untracked"
  if gp_source_is_trusted "$untracked"; then
    fail "an untracked writable file is not trusted"
  else
    pass "an untracked writable file is not trusted"
  fi

  local target link
  target="${dest}/real-motd"
  printf '%s\n' 'original' > "$target"
  link="${dest}/linked-motd"
  ln -s "$target" "$link"
  git -C "$repo" checkout -q -- scripts/motd/guest-portal-motd
  set +e
  out="$(gp_install_root_copy "$repo/scripts/motd/guest-portal-motd" "$link" 755 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne 0 ]]; then
    pass "symlink destination is refused"
  else
    fail "symlink destination is refused"
  fi
  assert_eq "symlink destination target was not replaced" "original" "$(cat "$target")"

  if sudo -n true >/dev/null 2>&1; then
    local rooted
    rooted="${dest}/rooted"
    sudo -n bash -c 'source "$1"; gp_install_root_copy "$2" "$3" 755' bash "$CLI" "$repo/scripts/motd/guest-portal-motd" "$rooted"
    owner="$(stat -c '%u:%g' "$rooted")"
    mode="$(stat -c '%a' "$rooted")"
    assert_eq "installed command is root-owned" "0:0" "$owner"
    assert_eq "installed command mode is 0755" "755" "$mode"
  else
    skip "root install ownership check needs passwordless sudo (sudo -n true)"
  fi
  rm -rf "$repo" "$dest"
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
  if ! sudo -n true >/dev/null 2>&1; then
    skip "service-user checkout and installed update need passwordless sudo (sudo -n true)"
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
if ! gp_source_is_trusted /opt/guest-portal/scripts/updateguest.sh; then
  echo "scoped safe.directory did not trust the service-owned checkout" >&2
  exit 1
fi

install -m 755 "${seed}/scripts/updateguest.sh" /usr/local/bin/updateguest
cat > "${shim}/git" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "${GP_GIT_LOG}"
exec /usr/bin/git "$@"
SH
chmod 755 "${shim}/git"
export GP_SYSTEMCTL_LOG="${slog}"
export GP_GIT_LOG="${work}/git.log"
export PATH="${shim}:/usr/bin:/bin"
/usr/local/bin/updateguest set-source "${origin}" main
: > "${slog}"
: > "${GP_GIT_LOG}"
/usr/local/bin/updateguest update -y
/usr/local/bin/updateguest update -y
restarts="$(grep -c 'restart guest-portal' "${slog}" || true)"
printf 'restarts=%s\n' "${restarts}"
printf '\n# VERIFIED-ORIGIN-COMMIT-2\n' >> "${seed}/scripts/motd/guest-portal-motd"
git -C "${seed}" add scripts/motd/guest-portal-motd
git -C "${seed}" commit -q -m 'verified second'
git -c "safe.directory=${origin}" -C "${seed}" push -q origin main
rm -rf /var/lib/guest-portal/source.git
mkdir -p /var/lib/guest-portal/source.git
: > "${GP_GIT_LOG}"
/usr/local/bin/updateguest update -y
fetches="$(grep -c 'source.git fetch' "${GP_GIT_LOG}" || true)"
printf 'fetches=%s\n' "${fetches}"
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
  assert_contains "one verified fetch installs the new origin commit" "$result" "fetches=1"
  assert_contains "origin URL and insteadOf attacks install nothing" "$result" "attacks-blocked"
}

test_root_git_ignores_checkout_helpers() {
  if ! sudo -n true >/dev/null 2>&1; then
    skip "root git helper check needs passwordless sudo (sudo -n true)"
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
  if ! sudo -n true >/dev/null 2>&1; then
    skip "root profile override check needs passwordless sudo (sudo -n true)"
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
