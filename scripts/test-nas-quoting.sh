#!/usr/bin/env bash
# Check that setup.sh does not interpolate NAS mount paths into bash -c / su -c,
# and that NAS values with control characters are rejected.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SETUP="$ROOT/setup.sh"
FAILED=0

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILED=1; }

if grep -nE 'bash -c[[:space:]]*["'\''].*\$\{(nas_mount|update_mount)\}' "$SETUP"; then
  fail "setup.sh still interpolates a mount path into bash -c"
else
  pass "setup.sh does not interpolate mount paths into bash -c"
fi

if grep -nE 'su -s /bin/sh -c '\''[^'\'']*\$\{(nas_mount|update_mount)\}' "$SETUP"; then
  fail "setup.sh still interpolates a mount path into su -c"
else
  pass "setup.sh does not interpolate mount paths into su -c"
fi

if grep -Fq "_ \"\$nas_mount\"" "$SETUP" && grep -Fq "_ \"\$update_mount\"" "$SETUP"; then
  pass "setup.sh passes the mount path as a positional argument"
else
  fail "setup.sh passes the mount path as a positional argument"
fi

eval "$(sed -n '/^nas_value_is_safe()/,/^}/p' "$SETUP")"
eval "$(sed -n '/^require_safe_nas_value()/,/^}/p' "$SETUP")"
# require_safe_nas_value, extracted from setup.sh, reports through msg_error.
# Call the stub here as well: shellcheck does not follow the eval'd function body.
msg_error() { :; }
msg_error "nas quoting stub"

if nas_value_is_safe "/mnt/nas/guest-photos"; then
  pass "plain NAS mount path is accepted"
else
  fail "plain NAS mount path is accepted"
fi

if nas_value_is_safe $'/mnt/nas/guest-photos\nid evil'; then
  fail "NAS mount path with a newline is rejected"
else
  pass "NAS mount path with a newline is rejected"
fi

if nas_value_is_safe $'/mnt/nas/\x01guest'; then
  fail "NAS mount path with a control character is rejected"
else
  pass "NAS mount path with a control character is rejected"
fi

if require_safe_nas_value "Mount point" $'bad\nvalue'; then
  fail "require_safe_nas_value rejects a newline"
else
  pass "require_safe_nas_value rejects a newline"
fi

# A crafted mount path must stay one argument to bash -c.
probe=$(bash -c 'printf "%s" "$1"' _ $'/mnt/nas/guest-photos\nid')
if [[ "$probe" == $'/mnt/nas/guest-photos\nid' ]]; then
  pass "positional bash -c keeps a newline inside the mount argument"
else
  fail "positional bash -c keeps a newline inside the mount argument"
fi

if [[ "$FAILED" -eq 0 ]]; then
  echo "nas quoting ok"
  exit 0
fi
exit 1
