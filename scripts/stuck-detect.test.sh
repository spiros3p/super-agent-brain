#!/usr/bin/env bash
# Offline tests for scripts/stuck-detect.sh. Tmp TSV fixtures only.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DETECT="$HERE/stuck-detect.sh"

TMP="$(mktemp -d /tmp/stuck-detect-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

pass=0; fail=0
check() { # <name> <got> <want>
  if [ "$2" = "$3" ]; then pass=$((pass+1)); printf 'ok   %s\n' "$1";
  else fail=$((fail+1)); printf 'FAIL %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3"; fi
}

HDR=$'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason'
seqn=1763630000
row() { # <lane> <ticket>
  seqn=$((seqn + 1))
  printf '%s\t2026-11-20T00:00:00Z\t%s\tbuild\tm\thigh\t%s\tbuild\treason\n' "$seqn" "$1" "$2"
}
rowr() { # <lane> <ticket> <repo>
  seqn=$((seqn + 1))
  printf '%s\t2026-11-20T00:00:00Z\t%s\tbuild\tm\thigh\t%s\tbuild\treason\t%s\n' "$seqn" "$1" "$2" "$3"
}

# 1. Under threshold clean.
LOG="$TMP/under.tsv"
{ printf '%s\n' "$HDR"; row build t1; row build t1; row build t2; } >"$LOG"
rc=0; out="$(bash "$DETECT" "$LOG")" || rc=$?
check under-threshold-exit "$rc" "0"
check under-threshold-no-stuck "$out" ""

# 2. Exactly 3 same ticket+lane -> exit 1 + STUCK line with all fields.
LOG="$TMP/exact.tsv"
{ printf '%s\n' "$HDR"; row build t1; row review t9; row build t1; row build t1; } >"$LOG"
rc=0; out="$(bash "$DETECT" "$LOG")" || rc=$?
check exactly-3-exit "$rc" "1"
check exactly-3-stuck-line "$out" "STUCK ticket=t1 lane=build count=3 window=20"

# 3. Same ticket, different lanes are not summed (2+2 < 3 each).
LOG="$TMP/lanes.tsv"
{ printf '%s\n' "$HDR"; row build t1; row review t1; row build t1; row review t1; } >"$LOG"
rc=0; out="$(bash "$DETECT" "$LOG")" || rc=$?
check different-lanes-exit "$rc" "0"
check different-lanes-no-stuck "$out" ""

# 4. Window slide: 3 old repeats fall out of the last-20 window.
LOG="$TMP/slide.tsv"
{
  printf '%s\n' "$HDR"
  row build old-1; row build old-1; row build old-1
  for i in $(seq 1 18); do row build "filler-$i"; done
} >"$LOG"
rc=0; out="$(bash "$DETECT" "$LOG")" || rc=$?
check window-slide-exit "$rc" "0"
check window-slide-no-stuck "$out" ""

# 5. Missing log -> exit 0 (must never block a first run).
rc=0; out="$(bash "$DETECT" "$TMP/no-such-log.tsv")" || rc=$?
check missing-log-exit "$rc" "0"
check missing-log-no-stuck "$out" ""

# 6. Header-only log -> exit 0.
LOG="$TMP/header-only.tsv"
printf '%s\n' "$HDR" >"$LOG"
rc=0; out="$(bash "$DETECT" "$LOG")" || rc=$?
check header-only-exit "$rc" "0"
check header-only-no-stuck "$out" ""

# 7. Bad flags/values -> exit 2.
rc=0; bash "$DETECT" --bogus >/dev/null 2>&1 || rc=$?
check bad-flag-exit "$rc" "2"
rc=0; bash "$DETECT" "$LOG" --window 0 >/dev/null 2>&1 || rc=$?
check bad-window-exit "$rc" "2"
rc=0; bash "$DETECT" "$LOG" --threshold abc >/dev/null 2>&1 || rc=$?
check bad-threshold-exit "$rc" "2"

# 8. Cross-repo same ticket+lane split 2+1 is not summed (repo-aware key).
LOG="$TMP/xrepo-split.tsv"
{ printf '%s\n' "$HDR"; rowr build t1 svc-a; rowr build t1 svc-b; rowr build t1 svc-a; } >"$LOG"
rc=0; out="$(bash "$DETECT" "$LOG")" || rc=$?
check cross-repo-split-exit "$rc" "0"
check cross-repo-split-no-stuck "$out" ""

# 9. Same ticket+lane+repo x3 -> stuck, repo= appended at end of STUCK line.
LOG="$TMP/xrepo-stuck.tsv"
{ printf '%s\n' "$HDR"; rowr build t1 svc-a; rowr build t1 svc-b; rowr build t1 svc-a; rowr build t1 svc-a; } >"$LOG"
rc=0; out="$(bash "$DETECT" "$LOG")" || rc=$?
check repo-stuck-exit "$rc" "1"
check repo-stuck-line "$out" "STUCK ticket=t1 lane=build count=3 window=20 repo=svc-a"

echo "---"
echo "passed: $pass, failed expectations: $fail"
[ "$fail" -eq 0 ]
