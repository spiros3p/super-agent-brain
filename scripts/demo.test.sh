#!/usr/bin/env bash
# Offline tests for scripts/demo.sh: run it twice (determinism), assert
# step markers + honesty labels, fail-then-pass evidence, <60s runtime.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEMO="$HERE/demo.sh"

TMP="$(mktemp -d /tmp/demo-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

pass=0; fail=0
check() { # <name> <got> <want>
  if [ "$2" = "$3" ]; then pass=$((pass+1)); printf 'ok   %s\n' "$1";
  else fail=$((fail+1)); printf 'FAIL %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3"; fi
}
assert_present() { # <name> <needle> <file>
  if grep -qF -- "$2" "$3"; then pass=$((pass+1)); printf 'ok   %s\n' "$1";
  else fail=$((fail+1)); printf 'FAIL %s (missing expected string)\n' "$1"; fi
}

check_run() { # <label> <logfile>
  local label="$1" log="$2" n elapsed
  for n in 1 2 3 4 5 6 7; do
    case "$n" in
      1) assert_present "$label-step1-marker" "[demo] step 1/7 INIT (REAL)" "$log" ;;
      2) assert_present "$label-step2-marker" "[demo] step 2/7 INTAKE (REAL)" "$log" ;;
      3) assert_present "$label-step3-marker" "[demo] step 3/7 PREFLIGHT (REAL)" "$log" ;;
      4) assert_present "$label-step4-marker" "[demo] step 4/7 DISPATCH (STUB)" "$log" ;;
      5) assert_present "$label-step5-marker" "[demo] step 5/7 CRITIC (REAL)" "$log" ;;
      6) assert_present "$label-step6-marker" "[demo] step 6/7 SITE BUILD (REAL)" "$log" ;;
      7) assert_present "$label-step7-marker" "[demo] step 7/7 SUMMARY (REAL)" "$log" ;;
    esac
  done
  assert_present "$label-real-label" "(REAL)" "$log"
  assert_present "$label-stub-label" "(STUB)" "$log"
  assert_present "$label-workspace-conf" "workspace.conf" "$log"
  assert_present "$label-prefix-fail" "pre-fix cli tests FAIL as expected" "$log"
  assert_present "$label-postfix-pass" "post-fix cli tests PASS" "$log"
  assert_present "$label-summary" "[demo] SUMMARY: 7/7 steps PASS" "$log"
  assert_present "$label-risk-low" "step 3 PASS: brief clean" "$log"
  elapsed="$(grep -o 'elapsed=[0-9]*s' "$log" | head -n 1 | cut -d= -f2 | tr -d s)"
  if [ -n "$elapsed" ] && [ "$elapsed" -lt 60 ]; then
    pass=$((pass+1)); printf 'ok   %s elapsed=%ss (<60s)\n' "$label-elapsed" "$elapsed"
  else
    fail=$((fail+1)); printf 'FAIL %s elapsed=%s (want <60)\n' "$label-elapsed" "${elapsed:-?}"
  fi
}

# Run 1: --keep-workdir so the step-1 workspace.conf can be asserted on disk.
rc=0
bash "$DEMO" --keep-workdir >"$TMP/run1.log" 2>&1 || rc=$?
check run1-exit "$rc" "0"
check_run run1 "$TMP/run1.log"
KEPT="$(grep -o 'workdir kept: .*' "$TMP/run1.log" | head -n 1 | cut -d' ' -f3)"
if [ -n "$KEPT" ] && [ -f "$KEPT/ws/scripts/workspace.conf" ]; then
  pass=$((pass+1)); printf 'ok   %s\n' "run1-workspace-conf-on-disk"
else
  fail=$((fail+1)); printf 'FAIL %s (kept=%s)\n' "run1-workspace-conf-on-disk" "$KEPT"
fi
if [ -n "$KEPT" ] && grep -qF "cli|FILL" "$KEPT/ws/scripts/workspace.conf" \
    && grep -qF "site|FILL" "$KEPT/ws/scripts/workspace.conf"; then
  pass=$((pass+1)); printf 'ok   %s\n' "run1-workspace-conf-rows"
else
  fail=$((fail+1)); printf 'FAIL %s\n' "run1-workspace-conf-rows"
fi
[ -z "$KEPT" ] || rm -rf "$KEPT"

# Run 2: default cleaned workdir, must be green again (determinism).
rc=0
bash "$DEMO" >"$TMP/run2.log" 2>&1 || rc=$?
check run2-exit "$rc" "0"
check_run run2 "$TMP/run2.log"

echo "---"
echo "passed: $pass, failed expectations: $fail"
[ "$fail" -eq 0 ]
