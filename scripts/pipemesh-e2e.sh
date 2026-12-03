#!/usr/bin/env bash
# Run the e2e suite on a Pipemesh runner: the e2e_xlarge job in
# .pipemesh/ci.yaml, and by hand on such a runner to debug it.
#
#   scripts/pipemesh-e2e.sh
#
# One job on an xlarge runner (16 vCPU, a node of its own): it builds the
# e2e test binaries in place and runs lane 1 with one test per CPU, then the
# version test alone, as scripts/e2e-shard.sh's shards do between them (the
# filters are that script's). Upstream's four shards are 4-vCPU machines; a
# 16-vCPU node runs the same ~96 thread-minutes of tests with the same
# thread-per-CPU ratio, without four downloads of one build.
#
# Run as root, in the job's container (the toolchain image, with `as-ci`).
# A Pipemesh job's `/` is overlayfs, as an RWX task's is, so the tests run
# inside scripts/rwx-export-root.sh's export root, made on the pod's disk
# under the workspace. That script needs passwordless sudo, which the `ci`
# user the tests run as is given here: the container is the job's own.
set -euo pipefail

[ $# -eq 0 ] || { echo "usage: $0" >&2; exit 2; }
[ "$(id -u)" = 0 ] || { echo "$0: run as root (it gives \`ci\` sudo)" >&2; exit 1; }

echo 'ci ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/ci
chmod 440 /etc/sudoers.d/ci

export DAD_EXPORT_ROOT=1 DAD_EXPORT_ROOT_BASE="$PWD/.export-root"
mkdir -p "$DAD_EXPORT_ROOT_BASE"

# The pinned OpenCode installs (about a minute of npm) come from the job's
# cache, `.opencode-cache` in the workspace. The installer leaves a prefix
# that already holds the pinned version alone, so a restored copy is
# checked and kept; the result is copied back for the cache to save.
cache=$PWD/.opencode-cache
installs=$(getent passwd ci | cut -d: -f6)/.local/share/dot-agent-deck
mkdir -p "$installs"
if [ -d "$cache" ]; then cp -a "$cache/." "$installs/"; fi
chown -R ci:ci "$(dirname "$(dirname "$installs")")"
as-ci scripts/install-pinned-opencode.sh
rm -rf "$cache" && mkdir -p "$cache"
cp -a "$installs/opencode-1" "$installs/opencode-2" "$cache/"

lane1='binary(/^e2e_/) | (package(dot-agent-deck) & test(/(^|::)e2e_only[a-z0-9_]*::/))'
version='test(=version_001_injected_build_env_reaches_the_binary)'
run() { as-ci scripts/rwx-export-root.sh cargo nextest run --workspace --features e2e --retries 1 "$@"; }

as-ci cargo nextest run --workspace --features e2e --no-run
run -E "($lane1) & not $version"
# Alone, so its nested build may use every core (scripts/e2e-shard.sh).
export DAD_E2E_NESTED_BUILD_JOBS=all
run -E "$version"
