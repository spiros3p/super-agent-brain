#!/usr/bin/env bash
# Offline tests for scripts/audit-lane-dispatch.sh. Pins the architect-*
# widening (audit3 #1): fallback architect rows are audited like architect.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AUDIT="$HERE/audit-lane-dispatch.sh"

TMP="$(mktemp -d /tmp/audit-lane-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
HDR=$'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\trepo\tdir'

# architect-fallback with build task_class and empty reason violates both
# architect checks; a reasoned architecture row and a build row are clean.
LOG="$TMP/bad.tsv"
{
  printf '%s\n' "$HDR"
  printf '1763630000\t2026-11-20T00:00:00Z\tarchitect-fallback\tplan\tnvidia/moonshotai/kimi-k3.1-pro\thigh\tafb-1\tbuild\t\tplatform\t/workspace/x\n'
  printf '1763630001\t2026-11-20T00:00:01Z\tarchitect\tplan\topencode-go/minimax-m4\thigh\tarch-1\tarchitecture\tbuild blocked on X\tplatform\t/workspace/x\n'
  printf '1763630002\t2026-11-20T00:00:02Z\tbuild\tbuild\topencode-go/muse-ember-1.1\thigh\tbld-1\tbuild\t\tplatform\t/workspace/x\n'
} >"$LOG"
rc=0; out="$(bash "$AUDIT" "$LOG" 2>&1)" || rc=$?
if [ "$rc" -eq 1 ] \
  && printf '%s' "$out" | grep -q "VIOLATION no-reason lane=architect-fallback"; then
  echo "ok: architect-fallback-no-reason-flagged"; PASS=$((PASS+1))
else
  echo "NOT OK: architect-fallback row not flagged (rc=$rc):"; printf '%s\n' "$out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
if printf '%s' "$out" | grep -q "VIOLATION flagship-task-class lane=architect-fallback"; then
  echo "ok: architect-fallback-task-class-flagged"; PASS=$((PASS+1))
else
  echo "NOT OK: architect-fallback task-class not flagged:"; printf '%s\n' "$out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# Clean log (reasoned architect/build rows only) passes.
LOG2="$TMP/good.tsv"
{
  printf '%s\n' "$HDR"
  printf '1763630001\t2026-11-20T00:00:01Z\tarchitect\tplan\topencode-go/minimax-m4\thigh\tarch-1\tarchitecture\tbuild blocked on X\tplatform\t/workspace/x\n'
  printf '1763630003\t2026-11-20T00:00:03Z\tarchitect-fallback\tplan\tnvidia/moonshotai/kimi-k3.1-pro\thigh\tafb-2\tarchitecture\tbuild blocked on Y\tplatform\t/workspace/x\n'
  printf '1763630002\t2026-11-20T00:00:02Z\tbuild\tbuild\topencode-go/muse-ember-1.1\thigh\tbld-1\tbuild\t\tplatform\t/workspace/x\n'
} >"$LOG2"
rc=0; out="$(bash "$AUDIT" "$LOG2" 2>&1)" || rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok: clean-log-passes"; PASS=$((PASS+1))
else
  echo "NOT OK: clean log should pass (rc=$rc):"; printf '%s\n' "$out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# --repos removed (step 8a): provenance auditing deleted, unknown-arg exit 2.
rc=0; out="$(bash "$AUDIT" --repos "org/repo" 2>&1)" || rc=$?
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -qF "unknown arg --repos"; then
  echo "ok: repos-option-removed-unknown-arg"; PASS=$((PASS+1))
else
  echo "NOT OK: --repos should exit 2 unknown-arg (rc=$rc):"; printf '%s\n' "$out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
