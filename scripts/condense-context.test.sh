#!/usr/bin/env bash
# Offline tests for scripts/condense-context.sh: local files only, no network.
# Covers passthrough, elision (marker/head/tail/budget), summary mode,
# IDEAS/raw digest pointer, error exits, env budget, tiny budget.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONDENSE="$HERE/condense-context.sh"

TMP="$(mktemp -d /tmp/condense-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi; }
has() { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 (missing: $3)"; fi; }
lacks() { if grep -qF -- "$3" "$2"; then bad "$1 (unexpected: $3)"; else ok "$1"; fi; }
le() { if [ "$2" -le "$3" ]; then ok "$1"; else bad "$1 (got $2 want <= $3)"; fi; }

rc=0
run_condense() { # <args...> : sets rc, writes $TMP/out $TMP/err
  rc=0
  bash "$CONDENSE" "$@" >"$TMP/out" 2>"$TMP/err" || rc=$?
}
out_len() { wc -c <"$1" | tr -d ' '; }

# Fixtures: small file, large line-patterned file (~14k), summary file.
printf 'hello\nsmall world\n' >"$TMP/small.txt"
: >"$TMP/large.txt"
i=1
while [ "$i" -le 300 ]; do
  printf 'line-%04d-abcdefghijklmnopqrstuvwxyz0123456789\n' "$i" >>"$TMP/large.txt"
  i=$((i+1))
done
printf 'SUMMARY-HEAD summary body text\n' >"$TMP/summary.txt"

# 1. Small input passthrough: byte-identical, exit 0, no footer/marker.
run_condense "$TMP/small.txt"
eq "passthrough-exit" "$rc" "0"
if cmp -s "$TMP/small.txt" "$TMP/out"; then ok "passthrough-identical"; else bad "passthrough-identical"; fi
lacks "passthrough-no-footer" "$TMP/out" "raw: "
lacks "passthrough-no-marker" "$TMP/out" "[condensed:"

# 2. Large input elided under explicit budget: <=budget, marker with exact
#    elided count, first bytes == input head, last bytes pre-footer == tail.
BUDGET=1000
run_condense --budget "$BUDGET" "$TMP/large.txt"
eq "elided-exit" "$rc" "0"
le "elided-within-budget" "$(out_len "$TMP/out")" "$BUDGET"
has "elided-footer" "$TMP/out" "raw: $TMP/large.txt"
IN_LEN="$(out_len "$TMP/large.txt")"
ELIDED="$(grep -o '\[condensed: elided [0-9]* chars\]' "$TMP/out" | head -n1 | sed -E 's/.*elided ([0-9]+) chars.*/\1/')"
if [ -n "$ELIDED" ]; then ok "elided-marker-present"; else bad "elided-marker-present"; ELIDED=0; fi
MARKER="[condensed: elided $ELIDED chars]"
FOOTER="raw: $TMP/large.txt"$'\n'
FOOTER_LEN=$(printf '%s' "$FOOTER" | wc -c | tr -d ' ')
# Script reserves marker(+newline) + footer + 2 separator bytes.
EXP_KEPT=$((BUDGET - (${#MARKER} + 1) - FOOTER_LEN - 2))
EXP_ELIDED=$((IN_LEN - EXP_KEPT))
eq "elided-count-exact" "$ELIDED" "$EXP_ELIDED"
HEAD_LEN=$((EXP_KEPT / 2))
TAIL_LEN=$((EXP_KEPT - HEAD_LEN))
head -c "$HEAD_LEN" "$TMP/large.txt" >"$TMP/exp-head"
head -c "$HEAD_LEN" "$TMP/out" >"$TMP/got-head"
if cmp -s "$TMP/exp-head" "$TMP/got-head"; then ok "elided-head-bytes"; else bad "elided-head-bytes"; fi
STRIPPED_LEN=$(( $(out_len "$TMP/out") - FOOTER_LEN ))
head -c "$STRIPPED_LEN" "$TMP/out" >"$TMP/stripped"
tail -c "$TAIL_LEN" "$TMP/large.txt" >"$TMP/exp-tail"
tail -c "$TAIL_LEN" "$TMP/stripped" >"$TMP/got-tail"
if cmp -s "$TMP/exp-tail" "$TMP/got-tail"; then ok "elided-tail-bytes"; else bad "elided-tail-bytes"; fi

# 3. Summary mode: output starts with summary content, footer present.
run_condense --budget 200 --summary "$TMP/summary.txt" "$TMP/large.txt"
eq "summary-exit" "$rc" "0"
le "summary-within-budget" "$(out_len "$TMP/out")" "200"
SUMMARY_HEAD="$(head -c 10 "$TMP/summary.txt")"
eq "summary-starts" "$(head -c 10 "$TMP/out")" "$SUMMARY_HEAD"
has "summary-footer" "$TMP/out" "raw: $TMP/large.txt"

# 3b. Oversized summary is itself budget-capped.
: >"$TMP/big-summary.txt"
i=1
while [ "$i" -le 200 ]; do
  printf 'sum-%04d-abcdefghijklmnopqrstuvwxyz0123456789\n' "$i" >>"$TMP/big-summary.txt"
  i=$((i+1))
done
run_condense --budget 500 --summary "$TMP/big-summary.txt" "$TMP/large.txt"
eq "big-summary-exit" "$rc" "0"
le "big-summary-within-budget" "$(out_len "$TMP/out")" "500"
eq "big-summary-starts" "$(head -c 8 "$TMP/out")" "$(head -c 8 "$TMP/big-summary.txt")"
has "big-summary-footer" "$TMP/out" "raw: $TMP/large.txt"

# 4. IDEAS/raw/* input gets digest pointer; other path does not.
mkdir -p "$TMP/IDEAS/raw"
cp "$TMP/large.txt" "$TMP/IDEAS/raw/note.txt"
run_condense --budget 500 "$TMP/IDEAS/raw/note.txt"
eq "ideas-exit" "$rc" "0"
has "ideas-digest-pointer" "$TMP/out" "digest: IDEAS/INDEX.md"
run_condense --budget 500 "$TMP/large.txt"
lacks "other-no-digest-pointer" "$TMP/out" "digest: IDEAS/INDEX.md"

# 5. Errors -> exit 2: missing input, bad budgets, unknown flag, bad summary,
#    missing input argument.
run_condense "$TMP/does-not-exist.txt"
eq "missing-input-exit" "$rc" "2"
run_condense --budget 0 "$TMP/small.txt"
eq "zero-budget-exit" "$rc" "2"
run_condense --budget abc "$TMP/small.txt"
eq "abc-budget-exit" "$rc" "2"
run_condense --budget -5 "$TMP/small.txt"
eq "neg-budget-exit" "$rc" "2"
run_condense --bogus "$TMP/small.txt"
eq "unknown-flag-exit" "$rc" "2"
run_condense --summary "$TMP/no-summary.txt" "$TMP/large.txt"
eq "missing-summary-exit" "$rc" "2"
run_condense
eq "no-input-exit" "$rc" "2"

# 6. Env budget fallback when --budget absent.
rc=0
CONDENSE_BUDGET=500 bash "$CONDENSE" "$TMP/large.txt" >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "env-budget-exit" "$rc" "0"
le "env-budget-within" "$(out_len "$TMP/out")" "500"
has "env-budget-elided" "$TMP/out" "[condensed: elided"

# 7. Tiny budget on large input: output <= budget, exit 0.
run_condense --budget 40 "$TMP/large.txt"
eq "tiny-budget-exit" "$rc" "0"
le "tiny-budget-within" "$(out_len "$TMP/out")" "40"

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
