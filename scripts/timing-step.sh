#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

# Runs one timing step of scripts/test-all.sh: `timing-step.sh FILTER -- COMMAND...` runs `COMMAND... --filter FILTER`.
# Project rule: a timing failure under load counts only if it also fails when rerun alone. When the step fails and the
# output names the failed tests and accounts for every issue, each of them is rerun once, one at a time: all pass = the
# step passes (each is appended to $TIMING_NOTES, if set, with both times), one fails = the step fails. A crash, a build
# error or any issue outside a named test is never treated as a timing failure. Tests of the timing steps only.
set -uo pipefail
filter="$1"; shift; [ "${1:-}" = "--" ] && shift
log="$(mktemp)"; trap 'rm -f "$log"' EXIT
plain() { sed $'s/\033\\[[0-9;]*m//g'; }

"$@" --filter "$filter" 2>&1 | tee "$log"
code="${PIPESTATUS[0]}"
[ "$code" -eq 0 ] && exit 0

failed="$(plain < "$log" | sed -nE 's/^.*Test ([A-Za-z0-9_]+)\(\) failed after ([0-9.]+) seconds with ([0-9]+) issues?\..*$/\1 \2 \3/p')"
total="$(plain < "$log" | sed -nE 's/^.*Test run with [0-9]+ tests? in [0-9]+ suites? failed after [0-9.]+ seconds with ([0-9]+) issues?\..*$/\1/p' | tail -1)"
named="$(printf '%s\n' "$failed" | awk 'NF { n += $3 } END { print n + 0 }')"
if [ -z "$failed" ] || [ "$total" != "$named" ]; then
  echo "timing-step: exit $code is not a timing failure that names every issue; not rerun" >&2
  exit "$code"
fi

status=0
while read -r name seconds _; do
  echo "timing-step: $name failed under load ($seconds s); rerunning it alone"
  # No stdin for the rerun: it would otherwise read the here-string below and swallow the remaining failed tests.
  if "$@" --filter "/${name}\\(\\)" < /dev/null 2>&1 | tee "$log"; [ "${PIPESTATUS[0]}" -eq 0 ]; then
    alone="$(plain < "$log" | sed -nE "s/^.*Test ${name}\(\) passed after ([0-9.]+) seconds.*\$/\1/p" | tail -1)"
    [ -n "$alone" ] || { echo "timing-step: the rerun of $name did not report that it passed" >&2; status=1; continue; }
    line="$name: failed after $seconds s under load, passed alone in $alone s"
    echo "$line"; [ -n "${TIMING_NOTES:-}" ] && echo "$line" >> "$TIMING_NOTES"
  else
    echo "timing-step: $name fails alone too" >&2; status=1
  fi
done <<< "$failed"
exit "$status"
