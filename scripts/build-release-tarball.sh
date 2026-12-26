#!/usr/bin/env bash
# Build the reproducible Guest Portal release tarball.
# install.sh is excluded so the pinned SHA-256 is not circular.
# The GitHub release must upload this exact file as Guest-Portal-v1.5.0.tar.gz.
set -euo pipefail

# Modes must not depend on the builder umask.
umask 022

root="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:-${root}/Guest-Portal-v1.5.0.tar.gz}"
prefix="Guest-Portal-v1.5.0"
# Fixed mtime so the archive hash does not depend on checkout time.
# SOURCE_DATE_EPOCH overrides it when a release build sets that variable.
epoch="${SOURCE_DATE_EPOCH:-1767225600}"

stage="$(/usr/bin/mktemp -d)"
cleanup() {
  /usr/bin/rm -rf -- "$stage"
}
trap cleanup EXIT

/usr/bin/mkdir -p "${stage}/${prefix}"
# Tracked files only, so local build products cannot change the hash.
# Modes come from the git index: 0644, or 0755 when the index says executable.
while IFS= read -r -d '' entry; do
  mode="${entry%% *}"
  rel="${entry#*$'\t'}"
  [[ "$rel" == "install.sh" ]] && continue
  src="${root}/${rel}"
  dest="${stage}/${prefix}/${rel}"
  /usr/bin/mkdir -p "$(/usr/bin/dirname "$dest")"
  /usr/bin/cp -P -- "$src" "$dest"
  case "$mode" in
    100755) /usr/bin/chmod 0755 "$dest" ;;
    100644) /usr/bin/chmod 0644 "$dest" ;;
    120000) ;;
    *)
      builtin printf '%s\n' "Refusing unexpected git mode ${mode} for ${rel}" >&2
      builtin exit 1
      ;;
  esac
done < <(/usr/bin/git -C "$root" ls-files -s -z)

/usr/bin/find "${stage}/${prefix}" -type d -exec /usr/bin/chmod 0755 {} +

/usr/bin/tar --sort=name --mtime="@${epoch}" --owner=0 --group=0 --numeric-owner \
  --mode='u+rwX,go+rX,go-w' \
  -C "$stage" -cf - "$prefix" | /usr/bin/gzip -n > "$out"

builtin printf '%s\n' "$out"
