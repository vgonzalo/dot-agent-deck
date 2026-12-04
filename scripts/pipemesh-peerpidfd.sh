#!/usr/bin/env bash
# On a kernel without SO_PEERPIDFD (before 6.5: Lambda's MicroVM runners
# run 6.1), build scripts/pipemesh-peerpidfd.c and preload it into every
# process of the job's container through /etc/ld.so.preload, so the
# composer probe can name its helper (see the .c file). On a newer kernel
# it does nothing.
#
# Run as root, in the job's container, before the tests. /etc/ld.so.preload
# rather than LD_PRELOAD: the e2e harness starts decks and agents with
# environments of their own, and the file reaches them all, inside
# scripts/pipemesh-e2e.sh's export root too (its /etc is the container's).
set -euo pipefail

kernel=$(uname -r)
if [ "$(printf '6.5\n%s\n' "${kernel%%-*}" | sort -V | head -n1)" = 6.5 ]; then
  echo "pipemesh-peerpidfd: kernel $kernel has SO_PEERPIDFD; nothing to do"
  exit 0
fi
[ "$(id -u)" = 0 ] || { echo "pipemesh-peerpidfd: run as root" >&2; exit 1; }

lib=/usr/local/lib/pipemesh-peerpidfd.so
cc -O2 -Wall -Werror -shared -fPIC -o "$lib" "$(dirname "$0")/pipemesh-peerpidfd.c" -ldl
echo "$lib" >>/etc/ld.so.preload
echo "pipemesh-peerpidfd: kernel $kernel has no SO_PEERPIDFD; preloading $lib"
