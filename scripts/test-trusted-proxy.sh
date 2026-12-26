#!/usr/bin/env bash
# Check updateguest trustedProxy validation and the upgrade prompt.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=updateguest.sh
source "$ROOT/scripts/updateguest.sh"

FAILED=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILED=1; }

if ! node -e 'require(process.argv[1])' "$ROOT/security-helpers.js"; then
  echo "FAIL: security-helpers.js could not load. Run npm ci before this test."
  exit 1
fi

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
expect_reject "reject mapped /97" "::ffff:192.0.2.0/97"
expect_reject "reject SIIT /111" "::ffff:0:192.0.2.0/111"
expect_reject "reject compat /96" "::192.0.2.0/96"
expect_reject "reject ::ffff:0:0:0:0/96" "::ffff:0:0:0:0/96"
expect_ok "mapped host becomes IPv4" "::ffff:192.0.2.8" "192.0.2.8"
expect_ok "mapped /112 becomes IPv4 /16" "::ffff:192.0.2.0/112" "192.0.2.0/16"
expect_ok "SIIT host becomes IPv4" "::ffff:0:192.0.2.8" "192.0.2.8"
expect_ok "compat host becomes IPv4" "::192.0.2.8" "192.0.2.8"
expect_ok "IPv6 loopback stays IPv6" "::1" "::1"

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
import os, pty, select, signal, sys, time
deadline = time.time() + 12
pid, fd = pty.fork()
if pid == 0:
    os.environ["CONFIG_DIR"] = os.environ["CONFIG_DIR"]
    os.execvp("bash", ["bash", "-c", "source \"$ROOT/scripts/updateguest.sh\"; CONFIG_DIR=\"$CONFIG_DIR\"; APP_USER=\"$APP_USER\"; APP_GROUP=\"$APP_GROUP\"; ASSUME_YES=false; DRY_RUN=false; TRUSTED_PROXY_ARG=\"\"; gp_configure_trusted_proxy"])
chunks = []
sent = False
while time.time() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.4)
    if not ready:
        waited, _status = os.waitpid(pid, os.WNOHANG)
        if waited == pid:
            break
        continue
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
waited, _status = os.waitpid(pid, os.WNOHANG)
if waited == 0:
    os.kill(pid, signal.SIGKILL)
    os.waitpid(pid, 0)
    sys.stderr.write("updateguest proxy prompt timed out\n")
    sys.exit(1)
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
eof_out="$(prompt_with $'0.0.0.0/0\n\x04')"
if [[ "$eof_out" == *"No proxy address was entered"* ]] && ! grep -q trustedProxy "${CONFIG_DIR}/config.json"; then
  pass "closed stdin after a refused address keeps loopback-only"
else
  fail "closed stdin after a refused address keeps loopback-only"
fi

write_config '{"adminUser":"admin"}'
cap_out="$(prompt_with $'0.0.0.0/0\n0.0.0.0/0\n0.0.0.0/0\n0.0.0.0/0\n0.0.0.0/0\n')"
if [[ "$cap_out" == *"refused too many times"* ]] && ! grep -q trustedProxy "${CONFIG_DIR}/config.json"; then
  pass "five refused addresses stop the update prompt"
else
  fail "five refused addresses stop the update prompt"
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

# setup.sh proxy prompt: extract the functions and stub validation against the repo helper.
SETUP="$ROOT/setup.sh"
# These are read by the setup.sh functions extracted below.
# shellcheck disable=SC2034
INFO=""
# shellcheck disable=SC2034
YW=""
# shellcheck disable=SC2034
CL=""
eval "$(sed -n '/^gp_tty_can_open()/,/^}/p' "$SETUP")"
eval "$(sed -n '/^gp_read_reply()/,/^}/p' "$SETUP")"
eval "$(sed -n '/^gp_warn_setup_proxy_skip()/,/^}/p' "$SETUP")"
eval "$(sed -n '/^gp_validate_setup_proxy()/,/^}/p' "$SETUP")"
eval "$(sed -n '/^gp_prompt_trusted_proxy()/,/^}/p' "$SETUP")"
export GP_TRUSTED_PROXY_HELPER="$ROOT/security-helpers.js"

nonint_bad="$(gp_prompt_trusted_proxy '::ffff:192.0.2.0/97' </dev/null 2>"$work/setup-nonint.err" || true)"
if [[ -z "$nonint_bad" ]] && grep -q 'left unchanged' "$work/setup-nonint.err" && grep -q 'locked out' "$work/setup-nonint.err"; then
  pass "non-interactive setup refuses a bad proxy and changes nothing"
else
  fail "non-interactive setup refuses a bad proxy and changes nothing"
fi

nonint_ok="$(gp_prompt_trusted_proxy '::ffff:192.0.2.8' </dev/null)"
if [[ "$nonint_ok" == "192.0.2.8" ]]; then
  pass "non-interactive setup stores the canonical proxy"
else
  fail "non-interactive setup stores the canonical proxy (got '${nonint_ok}')"
fi

setup_prompt_with() {
  local input="$1"
  PROMPT_INPUT="$input" SETUP="$SETUP" ROOT="$ROOT" python3 - << 'PY'
import os, pty, select, signal, sys, time
deadline = time.time() + 12
pid, fd = pty.fork()
if pid == 0:
    os.environ["GP_TRUSTED_PROXY_HELPER"] = os.environ["ROOT"] + "/security-helpers.js"
    os.execvp("bash", ["bash", "-c", r'''
INFO= YW= CL=
eval "$(sed -n '/^gp_tty_can_open()/,/^}/p' "$SETUP")"
eval "$(sed -n '/^gp_read_reply()/,/^}/p' "$SETUP")"
eval "$(sed -n '/^gp_warn_setup_proxy_skip()/,/^}/p' "$SETUP")"
eval "$(sed -n '/^gp_validate_setup_proxy()/,/^}/p' "$SETUP")"
eval "$(sed -n '/^gp_prompt_trusted_proxy()/,/^}/p' "$SETUP")"
gp_prompt_trusted_proxy ""
'''])
chunks = []
sent = False
while time.time() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.4)
    if not ready:
        waited, _status = os.waitpid(pid, os.WNOHANG)
        if waited == pid:
            break
        continue
    try:
        data = os.read(fd, 1024)
    except OSError:
        break
    if not data:
        break
    chunks.append(data)
    if not sent and b"Reverse proxy" in b"".join(chunks):
        os.write(fd, os.environ["PROMPT_INPUT"].encode())
        sent = True
waited, _status = os.waitpid(pid, os.WNOHANG)
if waited == 0:
    os.kill(pid, signal.SIGKILL)
    os.waitpid(pid, 0)
    sys.stderr.write("setup proxy prompt timed out\n")
    sys.exit(1)
sys.stdout.buffer.write(b"".join(chunks))
PY
}

interactive_out="$(setup_prompt_with $'::ffff:192.0.2.0/97\n192.0.2.8\n')"
if [[ "$interactive_out" == *"refused"* && "$interactive_out" == *"192.0.2.8"* ]]; then
  pass "interactive setup re-prompts after a refused proxy"
else
  fail "interactive setup re-prompts after a refused proxy"
fi

setup_eof_out="$(setup_prompt_with $'::ffff:192.0.2.0/97\n\x04')"
if [[ "$setup_eof_out" == *"No proxy address was entered"* ]]; then
  pass "closed stdin stops the setup proxy prompt"
else
  fail "closed stdin stops the setup proxy prompt"
fi

setup_cap_out="$(setup_prompt_with $'0.0.0.0/0\n0.0.0.0/0\n0.0.0.0/0\n0.0.0.0/0\n0.0.0.0/0\n')"
if [[ "$setup_cap_out" == *"refused too many times"* ]]; then
  pass "five refused addresses stop the setup proxy prompt"
else
  fail "five refused addresses stop the setup proxy prompt"
fi

# gp_read_tty takes the answer from the terminal, not from stdin.
tty_answer="$(
  ROOT="$ROOT" python3 - <<'PY'
import os, pty, select, signal, sys, time
deadline = time.time() + 12
stdin_r, stdin_w = os.pipe()
os.write(stdin_w, b"STDIN_LINE\n")
os.close(stdin_w)
pid, fd = pty.fork()
if pid == 0:
    os.dup2(stdin_r, 0)
    os.close(stdin_r)
    os.execvp("bash", ["bash", "-c", 'source "$ROOT/scripts/updateguest.sh"; answer=""; gp_read_tty answer 0 "tty-prompt: "; printf "TTY_ANSWER:%s\\n" "$answer"'])
os.close(stdin_r)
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
    if not sent and b"tty-prompt:" in b"".join(chunks):
        os.write(fd, b"TTY_LINE\n")
        sent = True
    waited, _status = os.waitpid(pid, os.WNOHANG)
    if waited == pid:
        break
else:
    os.kill(pid, signal.SIGKILL)
    os.waitpid(pid, 0)
    sys.stderr.write("gp_read_tty pty test timed out\n")
    sys.exit(1)
sys.stdout.buffer.write(b"".join(chunks))
PY
)" || true
if [[ "$tty_answer" == *"TTY_ANSWER:TTY_LINE"* && "$tty_answer" != *"TTY_ANSWER:STDIN_LINE"* ]]; then
  pass "gp_read_tty reads the terminal while stdin has a different line"
else
  fail "gp_read_tty reads the terminal while stdin has a different line"
fi

notty_rc=0
# shellcheck disable=SC2016
notty_out="$(setsid bash -c 'source "$1"; answer="unset"; if gp_read_tty answer 0 "tty-prompt: "; then printf "READ:%s\n" "$answer"; else printf "SKIP:%s\n" "$answer"; fi' bash "$ROOT/scripts/updateguest.sh" </dev/null 2>&1)" || notty_rc=$?
if [[ "$notty_rc" -eq 0 && "$notty_out" == *"SKIP:"* && "$notty_out" != *"tty-prompt:"* ]]; then
  pass "gp_read_tty skips when no terminal is available"
else
  fail "gp_read_tty skips when no terminal is available"
fi

if [[ "$FAILED" -eq 0 ]]; then
  echo "trusted proxy ok"
  exit 0
fi
exit 1
