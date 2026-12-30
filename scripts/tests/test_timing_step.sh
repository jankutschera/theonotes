#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

# Tests scripts/timing-step.sh with a fake test command: a timing test that fails once and passes alone, one that fails
# twice, a crash that names no test, a build error, issues outside any named test, and a clean pass.
# Run: bash scripts/tests/test_timing_step.sh
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/theo-timing-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT
count() { wc -l < "$1" | tr -d ' '; }
fail() { echo "FAIL: $1" >&2; exit 1; }

# The fake takes `--filter F` like `swift test`, counts its calls and answers by $FAKE and by whether F names one test.
cat > "$work/fake.sh" <<'FAKE'
#!/usr/bin/env bash
filter="$2"
cat > /dev/null   # a test command may read its stdin; the helper must not let it eat the list of failed tests
echo "$filter" >> "$FAKE_CALLS"
alone=0; case "$filter" in *'\(\)') alone=1 ;; esac
case "$FAKE:$alone" in
  once:0)     echo "✘ Test testPerfSlow() failed after 70.275 seconds with 1 issue."
              echo "✘ Test run with 17 tests in 14 suites failed after 422.861 seconds with 1 issue."; exit 1 ;;
  once:1)     echo "✔ Test testPerfSlow() passed after 32.378 seconds."; exit 0 ;;
  twice:0)    echo "✘ Test testPerfSlow() failed after 70.275 seconds with 1 issue."
              echo "✘ Test run with 17 tests in 14 suites failed after 422.861 seconds with 1 issue."; exit 1 ;;
  twice:1)    echo "✘ Test testPerfSlow() failed after 31.000 seconds with 1 issue."; exit 1 ;;
  two:0)      echo "✘ Test testPerfSlow() failed after 70.275 seconds with 1 issue."
              echo "✘ Test testPerfOther() failed after 12.000 seconds with 1 issue."
              echo "✘ Test run with 17 tests in 14 suites failed after 422.861 seconds with 2 issues."; exit 1 ;;
  two:1)      case "$filter" in /testPerfSlow*) echo "✔ Test testPerfSlow() passed after 32.378 seconds."; exit 0 ;;
                                *) echo "✘ Test testPerfOther() failed after 5.000 seconds with 1 issue."; exit 1 ;; esac ;;
  crash:*)    echo "Fatal error: Index out of range"; exit 132 ;;
  build:*)    echo "error: cannot find 'x' in scope"; exit 1 ;;
  stray:0)    echo "✘ Test testPerfSlow() failed after 70.275 seconds with 1 issue."
              echo "✘ Test run with 17 tests in 14 suites failed after 422.861 seconds with 2 issues."; exit 1 ;;
  stray:1)    echo "✔ Test testPerfSlow() passed after 32.378 seconds."; exit 0 ;;
  clean:*)    echo "✔ Test run with 17 tests in 14 suites passed after 90.000 seconds."; exit 0 ;;
esac
FAKE

step="$root/scripts/timing-step.sh"
[ -f "$step" ] || fail "scripts/timing-step.sh does not exist"
# run <mode>: sets code, $work/out, $work/calls, $work/notes
run() {
  : > "$work/calls"; : > "$work/notes"
  FAKE="$1" FAKE_CALLS="$work/calls" TIMING_NOTES="$work/notes" bash "$step" '/testPerf' -- bash "$work/fake.sh" < /dev/null > "$work/out" 2>&1
  code=$?
}

run clean;  [ "$code" = 0 ] || fail "a clean pass must pass"
[ "$(count "$work/calls")" = 1 ] && [ ! -s "$work/notes" ] || fail "a clean pass runs once and notes nothing"
echo "ok  a clean pass passes at once"

run once;   [ "$code" = 0 ] || { cat "$work/out" >&2; fail "fails once, passes alone: the step must pass"; }
[ "$(sed -n 2p "$work/calls")" = '/testPerfSlow\(\)' ] && [ "$(count "$work/calls")" = 2 ] || fail "only the failed test is rerun, once"
grep -q "testPerfSlow" "$work/notes" && grep -q "70.275" "$work/notes" && grep -q "32.378" "$work/notes" || fail "the note names the test with both numbers"
echo "ok  a timing failure that passes alone passes and is listed with both numbers"

run twice;  [ "$code" != 0 ] || fail "fails alone too: the step must fail"
echo "ok  a failure that also fails alone fails the step"

run two;    [ "$code" != 0 ] || fail "one of two fails alone: the step must fail"
[ "$(count "$work/calls")" = 3 ] || fail "each failed test is rerun, one at a time"
grep -q "testPerfSlow" "$work/notes" && ! grep -q "testPerfOther" "$work/notes" || fail "only the test that passed alone is listed as slow"
echo "ok  two failures are rerun one at a time, the one still failing fails the step"

run crash;  [ "$code" != 0 ] || fail "a crash must fail"
[ "$(count "$work/calls")" = 1 ] || fail "a crash is not rerun"
echo "ok  a crash that names no test fails without a rerun"

run build;  [ "$code" != 0 ] || fail "a build error must fail"
[ "$(count "$work/calls")" = 1 ] || fail "a build error is not rerun"
echo "ok  a build error fails without a rerun"

run stray;  [ "$code" != 0 ] || fail "an issue outside a named test must fail"
[ "$(count "$work/calls")" = 1 ] || fail "issues outside a named test are not rerun"
echo "ok  an issue that no named test explains fails without a rerun"
echo "timing-step: ok"
