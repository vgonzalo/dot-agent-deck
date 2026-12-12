#!/usr/bin/env bash
# Run the e2e suite on a Pipemesh runner: the e2e job in
# .pipemesh/ci.yaml, and by hand on such a runner to debug it.
# (2026-12-11: a run to measure release_lib, test and e2e_build on medium runners; not to merge.)
#
#   scripts/pipemesh-e2e.sh
#
# PIPEMESH_E2E_PART picks a part of it (default `all`, the whole run below):
# `build` installs the pinned OpenCode and archives the test binaries
# (e2e.tar.zst, the e2e_build job); `1`-`4` or `version` runs that shard of
# scripts/e2e-shard.sh from that archive (E2E_ARCHIVE, else e2e.tar.zst;
# the e2e_<shard> jobs).
#
# One job builds the e2e test binaries in place and runs lane 1 with one test
# per CPU (NEXTEST_TEST_THREADS), then the version test alone, as
# scripts/e2e-shard.sh's shards do between them (the filters are that
# script's). Upstream's four shards are 4-vCPU machines; one bigger runner
# runs the same ~96 thread-minutes of tests with the same thread-per-CPU
# ratio, without four downloads of one build.
#
# Run as root, in the job's container (the toolchain image, with `as-ci`).
# The tests run as `ci`, an ordinary user (see as-ci).
#
# The export root. `verify_export` (src/composer_probe/path_rule.rs) checks
# every directory from `/` down to an agent's export against its filesystem
# allow-list (ext2/3/4, XFS, Btrfs, tmpfs). A Pipemesh job's `/` is
# overlayfs, as an RWX task's is, so no export passes and the e2e tests that
# need an input box proved empty fail. Each test run therefore gets a root of
# its own, as scripts/rwx-export-root.sh builds one on RWX: in a private mount
# namespace, a directory on a disk-backed filesystem becomes the new `/`;
# `/` and `/var` are plain directories (root's, 0755), `/tmp` and `/var/tmp`
# empty ones (root's, 1777), and every other entry of `/` and `/var` is the
# job's own, bind-mounted (recursively) or re-created as the same symlink.
# The command then runs chrooted into it as `ci`.
#
# Why a copy and not rwx-export-root.sh: that script starts as the calling
# user and gains root with `sudo`. On a Lambda MicroVM runner every process
# has no_new_privs set (Lambda sets it on the VM's PID 1), so setuid sudo
# can't gain root there. Here the order is reversed: the script is root
# already, makes the namespace and the root, and only drops to `ci` (chroot
# --userspec), which no_new_privs allows. The command keeps this script's
# environment, with `ci`'s HOME, USER, LOGNAME and SHELL as as-ci sets them.
#
# The root's directory (DAD_EXPORT_ROOT_BASE, or the first of the candidates
# below on ext2/3/4, XFS or Btrfs): the workspace's `.export-root` where the
# workspace is on a disk (a k8s runner's pod), else `/cache`, the job's cache
# volume, where the workspace is in the container's overlay (a MicroVM).
#
# When the command exits, or this script is stopped by TERM, HUP or INT
# (which it forwards to the command and then waits for it), it unmounts every
# bind and then deletes only what it made: the contents of the new `/tmp`
# and `/var/tmp`, the entries it created, and the directory itself. It never
# removes anything recursively but those two temp directories, and removes
# nothing at all unless the mount table says nothing is mounted under the
# root any more. If it cannot read the table, or a mount will not detach, it
# leaves the root in place and says so ("left ... in place").
#
# A success does not prove the tests took the supported branch: lane 1
# passes on the unsupported one too. The `export-chain branch: supported`
# lines that `probe_026` and `probe_046` print are the check.
set -euo pipefail

die() {
  echo "pipemesh-e2e: $*" >&2
  exit 1
}

warn() {
  echo "pipemesh-e2e: $*" >&2
}

script=$(readlink -f "$0")

case ${PIPEMESH_E2E_STAGE:-main} in
main)
  [ $# -eq 0 ] || die "usage: $0"
  [ "$(id -u)" = 0 ] || die "run as root (it drops to \`ci\` for the tests)"
  part=${PIPEMESH_E2E_PART:-all}
  case $part in
  all | build | 1 | 2 | 3 | 4 | version) ;;
  *) die "unknown PIPEMESH_E2E_PART: $part (expected all, build, 1-4 or version)" ;;
  esac

  # The export root, which only a run of the tests needs.
  if [ "$part" != build ]; then
  base=${DAD_EXPORT_ROOT_BASE:-}
  if [ -z "$base" ]; then
    for candidate in "$PWD/.export-root" /cache/dad-export-root; do
      mkdir -p "$candidate"
      case $(stat -f -c %T "$candidate") in
      xfs | ext2/ext3 | btrfs)
        base=$candidate
        break
        ;;
      esac
    done
    [ -n "$base" ] || die "no candidate for the export root is on a disk-backed filesystem the export path rule accepts"
  fi
  # Canonical, so the mount stage's check of the mount table, which lists
  # canonical paths, compares like with like.
  base=$(readlink -e -- "$base") || die "$base does not exist"
  [ -d "$base" ] || die "$base is not a directory"
  case $(stat -f -c %T "$base") in
  xfs | ext2/ext3 | btrfs) ;;
  *) die "$base is on $(stat -f -c %T "$base"), not a disk-backed filesystem the export path rule accepts" ;;
  esac
  echo "pipemesh-e2e: export roots in $base ($(stat -f -c %T "$base"))"
  fi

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
  # Only a build saves them (its cache, the shards' artifact).
  case $part in
  build | all)
    rm -rf "$cache" && mkdir -p "$cache"
    cp -a "$installs/opencode-1" "$installs/opencode-2" "$cache/"
    ;;
  esac

  lane1='binary(/^e2e_/) | (package(dot-agent-deck) & test(/(^|::)e2e_only[a-z0-9_]*::/))'
  version='test(=version_001_injected_build_env_reaches_the_binary)'
  # as-ci's umask, which the chroot below keeps.
  umask 022
  run() {
    PIPEMESH_E2E_STAGE=mount DAD_EXPORT_ROOT_BASE="$base" DAD_EXPORT_ROOT_CWD="$PWD" \
      unshare --mount --propagation private -- "$script" \
      cargo nextest run --workspace --features e2e --retries 1 "$@"
  }

  case $part in
  build)
    # The test binaries in a nextest archive, which the shards run without
    # cargo: their workspace then needs no target/ (10 GB, most of what it
    # moved between jobs), as upstream's RWX e2e-build did.
    as-ci cargo nextest archive --workspace --features e2e --archive-file e2e.tar.zst
    du -sh e2e.tar.zst target 2>/dev/null
    exit 0
    ;;
  1 | 2 | 3 | 4 | version)
    # Extracted into the workspace, so target/ lands where the tests'
    # compile-time paths (`env!("CARGO_BIN_EXE_dot-agent-deck")`) point:
    # every runner clones into the same /builds/project.
    PIPEMESH_E2E_STAGE=mount DAD_EXPORT_ROOT_BASE="$base" DAD_EXPORT_ROOT_CWD="$PWD" \
      unshare --mount --propagation private -- "$script" \
      scripts/e2e-shard.sh "$part" cargo nextest run --archive-file "${E2E_ARCHIVE:-e2e.tar.zst}" \
      --workspace-remap . --extract-to . --extract-overwrite --retries 1
    exit 0
    ;;
  esac
  as-ci cargo nextest run --workspace --features e2e --no-run
  run -E "($lane1) & not $version"
  # Alone, so its nested build may use every core (scripts/e2e-shard.sh).
  export DAD_E2E_NESTED_BUILD_JOBS=all
  run -E "$version"

  # Before the job's cache is saved (.pipemesh/rust-trim.yaml then drops this
  # workspace's own crates): the version test's three nested builds, its own
  # scratch target dir (tests/e2e_version_injection.rs), cold by design and
  # gigabytes, are no use to the next run. What's left, largest last:
  rm -rf target/version-injection-e2e
  du -sh target/* target/debug/* 2>/dev/null | sort -h | tail -12
  ;;

mount)
  # Root, inside the private mount namespace.
  root=
  child=
  interrupted=
  made=()

  # 0: something is mounted at or under $root; 1: nothing is; 2: cannot tell.
  # Reads this namespace's mountinfo, whose mount points escape space, tab,
  # newline and backslash as octal, so $root is escaped the same way first.
  mounted_under_root() {
    local info mp enc=$root
    enc=${enc//\\/\\134}
    enc=${enc// /\\040}
    enc=${enc//$'\t'/\\011}
    enc=${enc//$'\n'/\\012}
    info=$(cat /proc/self/mountinfo) || return 2
    [ -n "$info" ] || return 2
    while read -r _ _ _ _ mp _; do
      if [ "$mp" = "$enc" ] || [[ $mp == "$enc"/* ]]; then return 0; fi
    done <<<"$info"
    return 1
  }

  # Unmount the root and every bind under it, then, only if the mount table
  # shows nothing left under it, delete what this script made and nothing
  # else: a recursive removal through a bind still in place would delete the
  # job's own files.
  cleanup() {
    local state=0 entry i
    [ -n "$root" ] || return 0
    umount -R "$root" 2>/dev/null || umount -R -l "$root" 2>/dev/null || true
    mounted_under_root || state=$?
    case $state in
    0)
      warn "left $root in place: a mount under it did not detach"
      return 0
      ;;
    2)
      warn "left $root in place: could not read the mount table"
      return 0
      ;;
    esac
    # The two temp directories are the only ones the run could fill, and
    # nothing is ever mounted on them.
    rm -rf --one-file-system -- "$root/tmp" "$root/var/tmp" || true
    for ((i = ${#made[@]} - 1; i >= 0; i--)); do
      entry=${made[i]}
      if [ -L "$entry" ] || [ -f "$entry" ]; then
        rm -f -- "$entry" || true
      elif [ -d "$entry" ]; then
        rmdir -- "$entry" || true
      fi
    done
    if [ -d "$root/var" ]; then rmdir -- "$root/var" || true; fi
    if ! rmdir -- "$root"; then
      warn "left $root in place: it holds something this script did not make"
    fi
  }

  # A signal before the command starts ends the script (and so runs
  # cleanup); once it runs, the signal goes to the command, and the loop
  # below waits for it to exit before cleaning up.
  on_signal() {
    if [ -n "$child" ]; then
      interrupted=1
      kill -s "$1" "$child" 2>/dev/null || true
    else
      exit $((128 + $(kill -l "$1")))
    fi
  }

  trap cleanup EXIT
  trap 'on_signal TERM' TERM
  trap 'on_signal HUP' HUP
  trap 'on_signal INT' INT

  cwd=$DAD_EXPORT_ROOT_CWD
  root=$(mktemp -d "$DAD_EXPORT_ROOT_BASE/dad-export-root.XXXXXX")
  unset PIPEMESH_E2E_STAGE DAD_EXPORT_ROOT_BASE DAD_EXPORT_ROOT_CWD
  chmod 0755 "$root"
  # A mount of its own, so `/` inside it is a mount point as everywhere else:
  # code that finds a path's filesystem in /proc/mounts finds none for a
  # chroot that is a plain directory (xtask-cross-version's
  # the_root_filesystem_is_identified). Every bind below hangs off it, so
  # one recursive unmount detaches them all.
  mount --bind "$root" "$root"

  # Mirror every entry of SRC into DEST except the names after it, recording
  # each entry it creates for cleanup.
  mirror() {
    local src=$1 dest=$2 path name skip
    shift 2
    shopt -s nullglob dotglob
    for path in "$src"/*; do
      name=${path##*/}
      for skip in "$@"; do
        if [ "$name" = "$skip" ]; then continue 2; fi
      done
      if [ -L "$path" ]; then
        ln -s "$(readlink "$path")" "$dest/$name"
        made+=("$dest/$name")
      elif [ -d "$path" ]; then
        mkdir "$dest/$name"
        made+=("$dest/$name")
        mount --rbind "$path" "$dest/$name"
      else
        touch "$dest/$name"
        made+=("$dest/$name")
        mount --bind "$path" "$dest/$name"
      fi
    done
    shopt -u nullglob dotglob
  }

  mirror "" "$root" tmp var
  mkdir -m 0755 "$root/var"
  mirror /var "$root/var" tmp
  mkdir -m 1777 "$root/tmp" "$root/var/tmp"

  # Root drops to `ci` here, the one step no_new_privs allows (it never gains
  # a privilege), with ci's groups and no capabilities. In the background so
  # the traps above can forward a signal; `<&0` keeps stdin, which a
  # background command otherwise gets as /dev/null, and `--default-signal`
  # undoes the SIGINT/SIGQUIT ignore bash gives one.
  chroot --userspec=ci:ci --groups="$(id -G ci | tr ' ' ,)" "$root" \
    /usr/bin/env --default-signal=INT,QUIT \
    HOME=/home/ci USER=ci LOGNAME=ci SHELL=/bin/bash \
    /bin/bash -c 'cd "$1" && shift && exec "$@"' bash "$cwd" "$@" <&0 &
  child=$!
  status=0
  while :; do
    interrupted=
    if wait "$child"; then status=0; else status=$?; fi
    # A forwarded signal interrupts `wait` before the command has exited.
    [ -n "$interrupted" ] || break
  done
  exit "$status"
  ;;

*)
  die "unknown stage: $PIPEMESH_E2E_STAGE"
  ;;
esac
