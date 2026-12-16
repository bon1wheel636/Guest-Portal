#!/bin/sh
# shellcheck disable=SC2317
# guest-portal-managed-command
# Interactive root shells only. Sourced from /etc/profile.d.
# The update-motd.d copy stays quiet when pam executes it, so this note
# is not printed twice. Failures are ignored.
#
# `return` leaves a sourced shell. When the file is executed instead,
# return fails and exit stops the process. Shellcheck assumes the file
# is sourced, so those exits look unreachable.
# shellcheck disable=SC2317

case $- in
  *i*) ;;
  *) return 0 2>/dev/null || exit 0 ;;
esac

_gp_uid=$(id -u 2>/dev/null || printf '%s' 1)
if [ "$_gp_uid" -ne 0 ]; then
  unset _gp_uid
  return 0 2>/dev/null || exit 0
fi
unset _gp_uid

# Root (EUID 0, or a login shell with no EUID whose id is 0) ignores
# GUEST_PORTAL_MOTD_SCRIPT so a caller cannot point this at another file.
if [ "${EUID:-}" = 0 ] || { [ -z "${EUID+x}" ] && [ "$(id -u 2>/dev/null || printf '%s' 1)" -eq 0 ]; }; then
  _gp_motd=/etc/update-motd.d/90-guest-portal
else
  _gp_motd=${GUEST_PORTAL_MOTD_SCRIPT:-/etc/update-motd.d/90-guest-portal}
fi
if [ ! -r "$_gp_motd" ]; then
  unset _gp_motd
  return 0 2>/dev/null || exit 0
fi

(
  # Read by the sourced login note.
  export GUEST_PORTAL_MOTD_SOURCED=1
  # shellcheck disable=SC1090
  . "$_gp_motd"
  guest_portal_motd
) || true
unset _gp_motd
