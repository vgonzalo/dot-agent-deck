#!/usr/bin/env bash
# TEMPORARY (terminal_003): runs xdotool and, when it fails, logs what it
# saw to $XDO_PROBE_LOG: its stderr, the display, and every window it can
# find with its name, visible or not.
err=$(mktemp)
xdotool "$@" 2>"$err"
rc=$?
if [ "$rc" -ne 0 ]; then
  {
    echo "=== xdotool $* -> exit $rc"
    sed 's/^/  stderr: /' "$err"
    echo "  DISPLAY=${DISPLAY-} XAUTHORITY=${XAUTHORITY-} LANG=${LANG-} uid=$(id -u)"
    echo "  visible: $(xdotool search --onlyvisible --name . 2>&1 | tr '\n' ' ')"
    for w in $( { xdotool search --name . ; xdotool search --class . ; xdotool search --classname . ; } 2>/dev/null | sort -u); do
      echo "  window $w name=[$(xdotool getwindowname "$w" 2>&1)] $(xdotool getwindowgeometry "$w" 2>&1 | tr '\n' ' ')"
    done
  } >>"${XDO_PROBE_LOG:-/dev/stderr}"
fi
rm -f "$err"
exit "$rc"
