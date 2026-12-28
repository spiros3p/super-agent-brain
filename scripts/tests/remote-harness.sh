#!/usr/bin/env bash
# remote-harness.sh - shared fixture harness for the remote-runner suites
# (test-remote-api.test.sh / test-remote-push.test.sh /
# test-remote-maintenance.test.sh). Sourced by each suite: sets test
# isolation (never hit the real runner), sources the entry
# remote-opencode-exec.sh (which sources remote-api/-payload/-push/
# -maintenance libs into this same shell, so test stubs of cmd_* helpers
# and transport functions keep working), defines check() counters, the
# fixtures path, the multi-file grep list for layout-independent source
# assertions, and the finish reporter.
set -euo pipefail

# Test isolation: never hit the real runner. Force a nonexistent env file
# and drop any password from the environment before sourcing or spawning.
unset OPENCODE_RUNNER_PASSWORD || true
export OPENCODE_RUNNER_ENV=/nonexistent
unset OPENCODE_RUNNER_PASSWORD || true

# HERE = scripts/ dir (this file lives in scripts/tests/). Absolute so
# spawned CLI paths and fixture paths resolve from any cwd.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$HERE/remote-opencode-exec.sh"

pass=0; fail=0
check() { # check <name> <got> <want>
  if [ "$2" = "$3" ]; then pass=$((pass+1)); printf 'ok   %s\n' "$1";
  else fail=$((fail+1)); printf 'FAIL %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3"; fi
}

# shellcheck disable=SC2034 # consumed by the sourcing suites
FIX="$HERE/remote-opencode-exec.fixtures"

# Source-layout grep seam (audit-p0 B6): assertions that grep the runner
# source must search the entry + all sourced libs, not the entry alone.
# shellcheck disable=SC2034 # consumed by the sourcing suites
REMOTE_GREP_FILES=("$HERE/remote-opencode-exec.sh" "$HERE/remote-api.sh" "$HERE/remote-payload.sh" "$HERE/remote-push.sh" "$HERE/remote-maintenance.sh")

remote_test_finish() {
  printf '\n%d passed, %d failed\n' "$pass" "$fail"
  [ "$fail" -eq 0 ]
}
