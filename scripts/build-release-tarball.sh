#!/usr/bin/env bash
# Build the reproducible Guest Portal release tarball.
# install.sh is excluded so the pinned SHA-256 is not circular.
# The GitHub release must upload this exact file as Guest-Portal-v1.5.0.tar.gz.
set -euo pipefail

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
while IFS= read -r -d '' rel; do
  [[ "$rel" == "install.sh" ]] && continue
  src="${root}/${rel}"
  dest="${stage}/${prefix}/${rel}"
  /usr/bin/mkdir -p "$(/usr/bin/dirname "$dest")"
  if [[ -L "$src" ]]; then
    /usr/bin/cp -P -- "$src" "$dest"
  else
    /usr/bin/cp -P -- "$src" "$dest"
  fi
done < <(/usr/bin/git -C "$root" ls-files -z)

/usr/bin/tar --sort=name --mtime="@${epoch}" --owner=0 --group=0 --numeric-owner \
  -C "$stage" -cf - "$prefix" | /usr/bin/gzip -n > "$out"

builtin printf '%s\n' "$out"
