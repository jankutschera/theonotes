#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors
#
# Opens Settings in a built Mac app (temporary library, never the real one) and checks that every tab is a visible
# toolbar button inside the window. A tab that does not fit moves into the » menu, where macOS greys it out (1.4.0).
# Needs a screen and Accessibility access for the terminal. Usage: check-settings-tabs.sh <App.app> <expected tab count>
set -euo pipefail
APP="${1:?usage: check-settings-tabs.sh <App.app> <expected tab count>}"
EXPECTED="${2:?usage: check-settings-tabs.sh <App.app> <expected tab count>}"
PLIST="$APP/Contents/Info.plist"
EXE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$PLIST")"
DATA="$(mktemp -d)/Library"
mkdir -p "$DATA"
"$APP/Contents/MacOS/$EXE" --data-dir "$DATA" >/dev/null 2>&1 &
PID=$!
trap 'kill "$PID" 2>/dev/null || true; rm -rf "$(dirname "$DATA")"' EXIT
sleep 8
OUT="$(osascript <<OSA
tell application "System Events"
  tell process "$EXE"
    click menu item "Settings…" of menu 1 of menu bar item "$EXE" of menu bar 1
    delay 3
    set w to window 1
    set p to position of w
    set s to size of w
    set out to "window " & (item 1 of p) & " " & (item 1 of s) & linefeed
    repeat with b in (every button of toolbar 1 of w)
      set bp to position of b
      set bs to size of b
      set out to out & "tab " & (description of b) & " " & (item 1 of bp) & " " & (item 1 of bs) & linefeed
    end repeat
    return out
  end tell
end tell
OSA
)"
echo "$OUT"
echo "$OUT" | awk -v want="$EXPECTED" '
  $1 == "window" { left = $2; right = $2 + $3 }
  $1 == "tab" { n++; edge = $(NF-1) + $NF; if (edge > right) { bad = bad " " $2 } }
  END {
    if (n != want) { printf "FAIL: %d tabs found, %d expected\n", n, want; exit 1 }
    if (bad != "") { printf "FAIL: outside the window:%s\n", bad; exit 1 }
    printf "OK: all %d tabs are visible\n", n
  }'
