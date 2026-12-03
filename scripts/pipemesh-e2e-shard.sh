#!/usr/bin/env bash
# Run one e2e shard on a Pipemesh runner: the e2e_shard job in
# .pipemesh/ci.yaml, and by hand on such a runner to debug one.
#
#   scripts/pipemesh-e2e-shard.sh SHARD ARCHIVE
#
# SHARD is what scripts/e2e-shard.sh takes (1-4 or `version`); ARCHIVE is the
# `cargo nextest archive` the e2e_build job produced.
#
# Run as root, in the job's container (the toolchain image, with `as-ci`).
# A Pipemesh job's `/` is overlayfs, as an RWX task's is, so the shard runs
# inside scripts/rwx-export-root.sh's export root, made on the pod's disk
# under the workspace. That script needs passwordless sudo, which the `ci`
# user the tests run as is given here: the container is the job's own.
set -euo pipefail

[ $# -eq 2 ] || { echo "usage: $0 SHARD ARCHIVE" >&2; exit 2; }
shard=$1
archive=$2
[ "$(id -u)" = 0 ] || { echo "$0: run as root (it gives \`ci\` sudo)" >&2; exit 1; }
[ -f "$archive" ] || { echo "$0: $archive is not a file" >&2; exit 1; }

echo 'ci ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/ci
chmod 440 /etc/sudoers.d/ci

export DAD_EXPORT_ROOT=1 DAD_EXPORT_ROOT_BASE="$PWD/.export-root"
mkdir -p "$DAD_EXPORT_ROOT_BASE"

# The pinned OpenCode installs (about a minute of npm) come from the job's
# cache, `.opencode-cache` in the workspace, keyed by the pins' lock files.
# The installer leaves a prefix that already holds the pinned version alone,
# so a restored copy is checked and kept; the result is copied back for the
# cache to save. The `version` shard runs no OpenCode test.
if [ "$shard" != version ]; then
  cache=$PWD/.opencode-cache
  installs=$(getent passwd ci | cut -d: -f6)/.local/share/dot-agent-deck
  mkdir -p "$installs"
  if [ -d "$cache" ]; then cp -a "$cache/." "$installs/"; fi
  chown -R ci:ci "$(dirname "$(dirname "$installs")")"
  as-ci scripts/install-pinned-opencode.sh
  rm -rf "$cache" && mkdir -p "$cache"
  cp -a "$installs/opencode-1" "$installs/opencode-2" "$cache/"
fi

exec as-ci scripts/rwx-export-root.sh scripts/e2e-shard.sh "$shard" \
  cargo nextest run --archive-file "$archive" --workspace-remap . \
  --extract-to . --extract-overwrite --retries 1
