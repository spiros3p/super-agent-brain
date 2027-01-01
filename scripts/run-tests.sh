#!/usr/bin/env bash
# Offline deterministic test suite: zero API keys, zero network calls.
# Runs the model-routing checker plus every discovered guard/role/queue test.
# Note: set -u without -e is intentional: every suite runs and failures are collected.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

# Per-suite timeout in seconds (coreutils timeout); 0 disables. Default 300.
TIMEOUT_SECS="${RUN_TESTS_TIMEOUT:-300}"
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

# Python parity (audit-p0 B4): ruff + pytest only when present — offline
# dev machines without the tools stay green with per-suite skip notes
# (never an "all passed" claim); CI installs pinned versions (see
# .github/workflows/offline-suite.yml). pytest detection: a `pytest`
# binary, else `python3 -m pytest`; each pytest suite runs or skips on
# its own line so an absent tool never hides behind the other suite.
py_failed=()
py_passed=0
skipped=()
run_python_check() { # <label> <cmd...>
  local label="$1"; shift
  echo "== $label"
  start_secs="$(date +%s)"
  rc=0
  if [ "$have_timeout" -eq 1 ]; then
    timeout "$TIMEOUT_SECS" "$@" || rc=$?
  else
    "$@" || rc=$?
  fi
  secs=$(( $(date +%s) - start_secs ))
  total_secs=$(( total_secs + secs ))
  if [ "$rc" -eq 0 ]; then
    echo "OK ${secs}s $label"
    py_passed=$(( py_passed + 1 ))
  else
    echo "FAIL ${secs}s $label"
    py_failed+=("$label")
  fi
}
skip_python_check() { # <label> <reason>
  echo "SKIP $1 ($2)"
  skipped+=("$1")
}
if command -v ruff >/dev/null 2>&1; then
  run_python_check "ruff check scripts" ruff check scripts
else
  skip_python_check "ruff check scripts" "ruff binary absent"
fi
pytest_cmd=()
if command -v pytest >/dev/null 2>&1; then
  pytest_cmd=(pytest)
elif python3 -m pytest --version >/dev/null 2>&1; then
  pytest_cmd=(python3 -m pytest)
fi
if [ "${#pytest_cmd[@]}" -gt 0 ]; then
  run_python_check "pytest (scripts/tests)" "${pytest_cmd[@]}" -q
  run_python_check "pytest (tests/blackbox)" "${pytest_cmd[@]}" -q tests/blackbox
else
  skip_python_check "pytest (scripts/tests)" "pytest absent: no pytest binary and python3 -m pytest unavailable"
  skip_python_check "pytest (tests/blackbox)" "pytest absent: no pytest binary and python3 -m pytest unavailable"
fi

shell_passed_count=$(( ${#suites[@]} - ${#failed[@]} ))
passed_count=$(( shell_passed_count + py_passed ))
skipped_count="${#skipped[@]}"
failed_count=$(( ${#failed[@]} + ${#py_failed[@]} ))
total_count=$(( ${#suites[@]} + py_passed + ${#py_failed[@]} + skipped_count ))
echo "Suites: $passed_count passed, $skipped_count skipped, $failed_count failed, $total_count total in ${total_secs}s."
if [ "$failed_count" -gt 0 ]; then
  echo "FAILED ($failed_count): "
  if [ "${#failed[@]}" -gt 0 ]; then printf '  %s\n' "${failed[@]}"; fi
  if [ "${#py_failed[@]}" -gt 0 ]; then printf '  %s\n' "${py_failed[@]}"; fi
  exit 1
fi
if [ "$skipped_count" -gt 0 ]; then
  echo "SKIPPED ($skipped_count):"
  printf '  %s\n' "${skipped[@]}"
  echo "Passed $passed_count suites; $skipped_count skipped (listed above)."
  exit 0
fi
echo "All $total_count offline suites passed."
