#!/usr/bin/env bash
# Check updateguest trustedProxy validation and the upgrade prompt.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=updateguest.sh
source "$ROOT/scripts/updateguest.sh"

FAILED=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILED=1; }

expect_ok() {
  local label="$1"
  local input="$2"
  local want="$3"
  local got
  if got="$(gp_normalize_trusted_proxy "$input")" && [[ "$got" == "$want" ]]; then
    pass "$label"
  else
    fail "$label (got '${got:-}')"
  fi
}

expect_reject() {
  local label="$1"
  local input="$2"
  if gp_normalize_trusted_proxy "$input" >/dev/null 2>&1; then
    fail "$label"
  else
    pass "$label"
  fi
}

expect_ok "valid IPv4 address" "192.0.2.8" "192.0.2.8"
expect_ok "valid IPv4 CIDR" "192.0.2.0/24" "192.0.2.0/24"
expect_ok "valid IPv6 address" "2001:db8::8" "2001:db8::8"
expect_ok "valid IPv6 CIDR" "2001:db8::/32" "2001:db8::/32"
expect_ok "comma-separated addresses" "192.0.2.8, 2001:db8::8" "192.0.2.8,2001:db8::8"

expect_reject "reject 0.0.0.0/0" "0.0.0.0/0"
expect_reject "reject ::/0" "::/0"
expect_reject "reject IPv4-mapped catch-all" "::ffff:0:0/96"
expect_reject "reject dotted IPv4-mapped catch-all" "::ffff:0.0.0.0/96"
expect_reject "reject uppercase dotted IPv4-mapped catch-all" "::FFFF:0.0.0.0/96"
expect_reject "reject dotted IPv4-compatible catch-all" "::0.0.0.0/96"
expect_reject "reject dotted compat catch-all in a list" "192.0.2.8,::0.0.0.0/96"
expect_reject "reject dotted mapped catch-all in a list" "::ffff:0.0.0.0/96,2001:db8::8"
expect_reject "reject IPv4-compatible catch-all" "::/96"
expect_reject "reject SIIT IPv4 catch-all" "::ffff:0:0:0/96"
expect_reject "reject bare unspecified IPv4" "0.0.0.0"
expect_reject "reject bare unspecified IPv6" "::"
expect_reject "reject a zone ID" "2001:db8::8%eth0"
expect_reject "reject IPv4 prefix shorter than /16" "192.0.2.0/15"
expect_reject "reject IPv6 prefix shorter than /32" "2001:db8::/31"
expect_reject "reject ::/16" "::/16"
expect_reject "reject 0.0.0.0/1" "0.0.0.0/1"
expect_reject "reject 128.0.0.0/1" "128.0.0.0/1"
expect_reject "reject garbage" "not-a-proxy"
expect_reject "reject a bad address in a list" "192.0.2.8, nope"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
CONFIG_DIR="$work"
APP_USER="$(id -un)"
APP_GROUP="$(id -gn)"

write_config() {
  printf '%s\n' "$1" > "${CONFIG_DIR}/config.json"
  chmod 600 "${CONFIG_DIR}/config.json"
}

write_config '{"adminUser":"admin","trustedProxy":"192.0.2.8"}'
ASSUME_YES=true
DRY_RUN=false
TRUSTED_PROXY_ARG=""
before="$(cat "${CONFIG_DIR}/config.json")"
gp_configure_trusted_proxy >/dev/null
after="$(cat "${CONFIG_DIR}/config.json")"
if [[ "$before" == "$after" ]]; then
  pass "already-set trustedProxy is left untouched"
else
  fail "already-set trustedProxy is left untouched"
fi

prompt_with() {
  local input="$1"
  PROMPT_INPUT="$input" CONFIG_DIR="$CONFIG_DIR" APP_USER="$APP_USER" APP_GROUP="$APP_GROUP" ROOT="$ROOT" python3 - << 'PY'
import os, pty, select, sys
pid, fd = pty.fork()
if pid == 0:
    os.environ["CONFIG_DIR"] = os.environ["CONFIG_DIR"]
    os.execvp("bash", ["bash", "-c", "source \"$ROOT/scripts/updateguest.sh\"; CONFIG_DIR=\"$CONFIG_DIR\"; APP_USER=\"$APP_USER\"; APP_GROUP=\"$APP_GROUP\"; ASSUME_YES=false; DRY_RUN=false; TRUSTED_PROXY_ARG=\"\"; gp_configure_trusted_proxy"])
chunks = []
sent = False
while True:
    ready, _, _ = select.select([fd], [], [], 5)
    if not ready:
        break
    try:
        data = os.read(fd, 1024)
    except OSError:
        break
    if not data:
        break
    chunks.append(data)
    if not sent and b"trustedProxy:" in b"".join(chunks):
        os.write(fd, os.environ["PROMPT_INPUT"].encode())
        sent = True
os.waitpid(pid, 0)
sys.stdout.buffer.write(b"".join(chunks))
PY
}

write_config '{"adminUser":"admin"}'
ASSUME_YES=false
DRY_RUN=false
TRUSTED_PROXY_ARG=""
skip_out="$(prompt_with $'skip\n')"
if [[ "$skip_out" == *"every client looks like the proxy"* ]] && ! grep -q trustedProxy "${CONFIG_DIR}/config.json"; then
  pass "skip keeps loopback-only and prints the warning"
else
  fail "skip keeps loopback-only and prints the warning"
fi

write_config '{"adminUser":"admin"}'
retry_out="$(prompt_with $'0.0.0.0/0\n192.0.2.8\n')"
if grep -q '"trustedProxy": "192.0.2.8"' "${CONFIG_DIR}/config.json" && [[ "$retry_out" == *"refused"* ]]; then
  pass "bad input is re-prompted and a valid address is saved"
else
  fail "bad input is re-prompted and a valid address is saved"
fi

write_config '{"adminUser":"admin"}'
ASSUME_YES=true
nonint_out="$(gp_configure_trusted_proxy)"
if [[ "$nonint_out" == *"updateguest update --trusted-proxy"* ]] && ! grep -q trustedProxy "${CONFIG_DIR}/config.json"; then
  pass "non-interactive update keeps loopback-only and says how to set it later"
else
  fail "non-interactive update keeps loopback-only and says how to set it later"
fi

write_config '{"adminUser":"admin"}'
ASSUME_YES=true
TRUSTED_PROXY_ARG="2001:db8::/32"
gp_configure_trusted_proxy >/dev/null
if grep -q '"trustedProxy": "2001:db8::/32"' "${CONFIG_DIR}/config.json"; then
  pass "--trusted-proxy saves a validated CIDR"
else
  fail "--trusted-proxy saves a validated CIDR"
fi
mode="$(stat -c '%a' "${CONFIG_DIR}/config.json")"
if [[ "$mode" == "600" ]]; then
  pass "trustedProxy write keeps mode 0600"
else
  fail "trustedProxy write keeps mode 0600"
fi

if [[ "$FAILED" -eq 0 ]]; then
  echo "trusted proxy ok"
  exit 0
fi
exit 1
