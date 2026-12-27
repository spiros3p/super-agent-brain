#!/usr/bin/env bash
# Offline deterministic test suite: zero API keys, zero network calls.
# Runs the model-routing checker plus every discovered guard/role/queue test.
# Note: set -u without -e is intentional: every suite runs and failures are collected.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

# Per-suite timeout in seconds (coreutils timeout); 0 disables.
TIMEOUT_SECS="${RUN_TESTS_TIMEOUT:-180}"
case "$TIMEOUT_SECS" in
  ''|*[!0-9]*)
    echo "run-tests: RUN_TESTS_TIMEOUT must be a non-negative integer (got: $TIMEOUT_SECS)" >&2
    exit 2
    ;;
esac
have_timeout=0
if [ "$TIMEOUT_SECS" != "0" ]; then
  if command -v timeout >/dev/null 2>&1; then
    have_timeout=1
  else
    echo "run-tests: timeout binary not found; running suites unbounded" >&2
  fi
fi

# Discovery: checker explicit first, then sorted unique test suites.
discovered=()
for pat in scripts/*.test.sh scripts/test-*.sh scripts/tests/test-*.sh; do
  [ -e "$pat" ] || continue
  discovered+=("$pat")
done
if [ "${#discovered[@]}" -eq 0 ]; then
  echo "run-tests: no test suites discovered (scripts/*.test.sh scripts/test-*.sh scripts/tests/test-*.sh)" >&2
  exit 2
fi
suites=(scripts/check-model-routing.sh)
while IFS= read -r suite; do
  suites+=("$suite")
done < <(printf '%s\n' "${discovered[@]}" | sort -u)
echo "Discovered ${#suites[@]} suites (scripts/check-model-routing.sh + $(( ${#suites[@]} - 1 )) discovered tests)."

failed=()
total_secs=0
for suite in "${suites[@]}"; do
  echo "== $suite"
  start_secs="$(date +%s)"
  rc=0
  if [ "$have_timeout" -eq 1 ]; then
    timeout "$TIMEOUT_SECS" bash "$suite" || rc=$?
  else
    bash "$suite" || rc=$?
  fi
  secs=$(( $(date +%s) - start_secs ))
  total_secs=$(( total_secs + secs ))
  if [ "$rc" -eq 0 ]; then
    echo "OK ${secs}s $suite"
  elif [ "$rc" -eq 124 ]; then
    echo "TIMEOUT ${secs}s $suite"
    failed+=("$suite")
  else
    echo "FAIL ${secs}s $suite"
    failed+=("$suite")
  fi
done

echo "Suites: $(( ${#suites[@]} - ${#failed[@]} )) passed, ${#failed[@]} failed, ${#suites[@]} total in ${total_secs}s."
if [ "${#failed[@]}" -gt 0 ]; then
  echo "FAILED (${#failed[@]}):"
  printf '  %s\n' "${failed[@]}"
  exit 1
fi
echo "All ${#suites[@]} offline suites passed."
