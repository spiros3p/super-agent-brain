#!/usr/bin/env bash
# Offline deterministic test suite: zero API keys, zero network calls.
# Runs the model-routing checker plus every guard/role/queue test.
# Note: set -u without -e is intentional: every suite runs and failures are collected.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

suites=(
  scripts/check-model-routing.sh
  scripts/check-model-routing.test.sh
  scripts/role-scope.test.sh
  scripts/check-adr-refs.test.sh
  scripts/dispatch-guard.test.sh
  scripts/opencode-exec.test.sh
  scripts/repo-queue.test.sh
  scripts/queue-pump.test.sh
  scripts/release-guard.test.sh
  scripts/check-brief-secrets.test.sh
  scripts/check-brief-risk.test.sh
  scripts/executor-preflight.test.sh
  scripts/test-executor-mode.sh
  scripts/test-remote-opencode-exec.sh
  scripts/auto-merge-deps.test.sh
  scripts/autoclose-info-tickets.test.sh
  scripts/test-pr-provenance.sh
  scripts/ticket-lib.test.sh
  scripts/tickets-remind.test.sh
  scripts/tests/test-opencode-exec-lock.sh
  scripts/tests/test-orchestrator-guard.sh
  scripts/audit-lane-dispatch.test.sh
  scripts/quota-meter.test.sh
  scripts/pr-notify.test.sh
  scripts/digest.test.sh
  scripts/secret-registry.test.sh
  scripts/stuck-detect.test.sh
  scripts/condense-context.test.sh
  scripts/init.test.sh
  scripts/doctor.test.sh
  scripts/check-brain-version.test.sh
  scripts/demo.test.sh
  scripts/sabo.test.sh
)

failed=()
for suite in "${suites[@]}"; do
  echo "== $suite"
  if ! bash "$suite"; then
    failed+=("$suite")
  fi
done

if [ "${#failed[@]}" -gt 0 ]; then
  echo "FAILED (${#failed[@]}):"
  printf '  %s\n' "${failed[@]}"
  exit 1
fi
echo "All ${#suites[@]} offline suites passed."
