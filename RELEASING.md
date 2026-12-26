# Releasing Guest Portal

The `v1.5.0` installer downloads one release asset. Until that release is published, the pinned URL returns 404.

1. Build the tarball from the tagged tree: `bash scripts/build-release-tarball.sh Guest-Portal-v1.5.0.tar.gz`
2. Check that `sha256sum Guest-Portal-v1.5.0.tar.gz` equals `GP_TARBALL_SHA256` in `install.sh`.
3. Upload that exact file to the GitHub release as the asset `Guest-Portal-v1.5.0.tar.gz`.

The build excludes `install.sh`. Do not replace the asset with a different archive.
