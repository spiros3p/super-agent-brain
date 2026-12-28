#!/usr/bin/env bash
# Offline tests for scripts/secret-registry.sh. Tmp state only, no network.
# record-verdict note redaction is covered here by a direct registry+verdict
# pipe check (chosen over extending role-scope.test.sh).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SR="$HERE/secret-registry.sh"

TMP="$(mktemp -d /tmp/secret-registry-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

STATE="$TMP/state"
export OPENCODE_EXEC_STATE="$STATE"

pass=0; fail=0
check() { # <name> <got> <want>
  if [ "$2" = "$3" ]; then pass=$((pass+1)); printf 'ok   %s\n' "$1";
  else fail=$((fail+1)); printf 'FAIL %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3"; fi
}
assert_absent() { # <name> <needle> <file> (never prints the needle)
  if grep -qF -- "$2" "$3"; then fail=$((fail+1)); printf 'FAIL %s (found forbidden string)\n' "$1";
  else pass=$((pass+1)); printf 'ok   %s\n' "$1"; fi
}
assert_present() { # <name> <needle> <file>
  if grep -qF -- "$2" "$3"; then pass=$((pass+1)); printf 'ok   %s\n' "$1";
  else fail=$((fail+1)); printf 'FAIL %s (missing expected string)\n' "$1"; fi
}

# 1. Missing registry: redact passthrough byte-identical (incl. no final NL).
printf 'bin \xff\x01 abcd1234 no-newline' >"$TMP/in.bin"
rc=0
OPENCODE_EXEC_STATE="$TMP/no-state" bash "$SR" redact --all <"$TMP/in.bin" >"$TMP/out.bin" || rc=$?
check missing-registry-exit "$rc" "0"
if cmp -s "$TMP/in.bin" "$TMP/out.bin"; then pass=$((pass+1)); printf 'ok   %s\n' "missing-registry-byte-identical"; else fail=$((fail+1)); printf 'FAIL %s\n' "missing-registry-byte-identical"; fi

# 2. Add + redact roundtrip; add output never carries the raw secret.
rc=0
printf '%s\n' 'roundtrip-secret-1' | bash "$SR" add --ticket tick-a >"$TMP/add-out" 2>"$TMP/add-err" || rc=$?
check add-exit "$rc" "0"
assert_absent add-stdout-no-secret 'roundtrip-secret-1' "$TMP/add-out"
assert_absent add-stderr-no-secret 'roundtrip-secret-1' "$TMP/add-err"
out="$(printf 'prefix roundtrip-secret-1 suffix\n' | bash "$SR" redact --all)"
check redact-roundtrip "$out" 'prefix [REDACTED] suffix'
out="$(printf 'roundtrip-secret-1 and roundtrip-secret-1\n' | bash "$SR" redact)"
check redact-multi-per-line "$out" '[REDACTED] and [REDACTED]'

# 3. Registry file mode is 0600.
check registry-mode "$(stat -c '%a' "$STATE/secrets.tsv")" "600"

# 4. Longest-first overlap: longer value wins whole, no residue.
printf '%s\n' 'abcd1234' | bash "$SR" add --ticket tick-a >/dev/null 2>&1
printf '%s\n' 'abcd1234XYZ99' | bash "$SR" add --ticket tick-a >/dev/null 2>&1
printf 'pre abcd1234XYZ99 post abcd1234 end\n' | bash "$SR" redact --all >"$TMP/overlap-out"
check overlap-longest-first "$(cat "$TMP/overlap-out")" 'pre [REDACTED] post [REDACTED] end'
assert_absent overlap-no-residue 'XYZ99' "$TMP/overlap-out"
assert_absent redact-no-raw-secret 'abcd1234XYZ99' "$TMP/overlap-out"

# 5. Regex-metachar secret matches literally only; near-miss untouched.
printf '%s\n' 'a.b*c+d?e[f]h' | bash "$SR" add --ticket tick-b >/dev/null 2>&1
out="$(printf 'lit a.b*c+d?e[f]h near aXb*c+d?e[f]h end\n' | bash "$SR" redact --all)"
check metachar-literal "$out" 'lit [REDACTED] near aXb*c+d?e[f]h end'

# 6. Per-ticket scoping vs --all (and no-flag defaults to --all).
printf '%s\n' 'ticketb-secret-9' | bash "$SR" add --ticket tick-b >/dev/null 2>&1
inp='roundtrip-secret-1 ticketb-secret-9'
out="$(printf '%s\n' "$inp" | bash "$SR" redact --ticket tick-a)"
check scope-ticket-a "$out" '[REDACTED] ticketb-secret-9'
out="$(printf '%s\n' "$inp" | bash "$SR" redact --ticket tick-b)"
check scope-ticket-b "$out" 'roundtrip-secret-1 [REDACTED]'
out="$(printf '%s\n' "$inp" | bash "$SR" redact --all)"
check scope-all "$out" '[REDACTED] [REDACTED]'
out="$(printf '%s\n' "$inp" | bash "$SR" redact)"
check scope-no-flag-is-all "$out" '[REDACTED] [REDACTED]'

# 7. Final-newline absence preserved by redact.
printf 'tail roundtrip-secret-1' | bash "$SR" redact --all >"$TMP/nonl-out"
exp='tail [REDACTED]'
check no-final-newline-content "$(cat "$TMP/nonl-out")" "$exp"
check no-final-newline-bytes "$(wc -c <"$TMP/nonl-out" | tr -d ' ')" "$(printf '%s' "$exp" | wc -c | tr -d ' ')"

# 8. Add validation: short / empty / tab / embedded-newline all die 64.
rc=0; printf 'abc123\n' | bash "$SR" add --ticket tick-a >"$TMP/short-out" 2>"$TMP/short-err" || rc=$?
check short-add-exit "$rc" "64"
assert_absent short-add-no-secret 'abc123' "$TMP/short-out"
assert_absent short-add-err-no-secret 'abc123' "$TMP/short-err"
rc=0; printf '' | bash "$SR" add --ticket tick-a >/dev/null 2>&1 || rc=$?
check empty-add-exit "$rc" "64"
rc=0; printf 'abcd\t1234\n' | bash "$SR" add --ticket tick-a >/dev/null 2>&1 || rc=$?
check tab-add-exit "$rc" "64"
rc=0; printf 'abcd1234\nsecond1\n' | bash "$SR" add --ticket tick-a >/dev/null 2>&1 || rc=$?
check embedded-newline-add-exit "$rc" "64"

# 9. record-verdict pipe check: --note secret redacted in verdicts.tsv.
RV_STATE="$TMP/rv-state"; mkdir -p "$RV_STATE"
printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n' >"$RV_STATE/dispatch-log.tsv"
printf '1700000100\t2026-12-01T00:00:00Z\taudits\tplan\topencode-go/muse-ember-1.1\thigh\ttick-rv\tresearch\t\n' >>"$RV_STATE/dispatch-log.tsv"
printf '%s\n' 'verdict-secret-42' | OPENCODE_EXEC_STATE="$RV_STATE" bash "$SR" add --ticket tick-rv >/dev/null 2>&1
rc=0
ROLE_SCOPE_ALLOW_TESTS=1 OPENCODE_EXEC_STATE="$RV_STATE" bash "$HERE/record-verdict.sh" \
  --ticket tick-rv --audit-ref 1700000100 --path 'tests/**' \
  --note 'leak verdict-secret-42 end' >"$TMP/rv-out" 2>"$TMP/rv-err" || rc=$?
check record-verdict-exit "$rc" "0"
assert_present verdict-note-redacted '[REDACTED]' "$RV_STATE/verdicts.tsv"
assert_absent verdict-note-no-secret 'verdict-secret-42' "$RV_STATE/verdicts.tsv"
assert_absent record-verdict-out-no-secret 'verdict-secret-42' "$TMP/rv-out"
assert_absent record-verdict-err-no-secret 'verdict-secret-42' "$TMP/rv-err"

# 10. Forced stage failure (PATH-shim failing awk): fail closed — nonzero
# rc, empty stdout (no secret passthrough), error on stderr.
mkdir -p "$TMP/shim"
printf '#!/bin/sh\necho shim-awk-boom >&2\nexit 1\n' >"$TMP/shim/awk"
chmod +x "$TMP/shim/awk"
rc=0
printf 'prefix roundtrip-secret-1 suffix\n' | PATH="$TMP/shim:$PATH" bash "$SR" redact --all >"$TMP/stagefail-out" 2>"$TMP/stagefail-err" || rc=$?
check stage-failure-exit "$rc" "64"
check stage-failure-stdout-empty "$(wc -c <"$TMP/stagefail-out" | tr -d ' ')" "0"
assert_absent stage-failure-no-secret 'roundtrip-secret-1' "$TMP/stagefail-out"

# 11. JSON-escaped form: secret containing double-quote + backslash; the
# escaped form inside JSON quotes redacts, and the literal still does.
printf '%s\n' 'ab"cd\efgh-1234' | bash "$SR" add --ticket tick-json >/dev/null 2>&1
printf '%s\n' '{"x":"ab\"cd\\efgh-1234"}' | bash "$SR" redact --all >"$TMP/json-out"
check json-escape-redacted "$(cat "$TMP/json-out")" '{"x":"[REDACTED]"}'
assert_absent json-escape-no-literal 'ab"cd\efgh-1234' "$TMP/json-out"
assert_absent json-escape-no-escaped 'ab\"cd\\efgh-1234' "$TMP/json-out"
out="$(printf '%s\n' 'lit ab"cd\efgh-1234 end' | bash "$SR" redact --all)"
check json-literal-still-redacted "$out" 'lit [REDACTED] end'

# 12. Embedded CR in secret value dies 64.
rc=0; printf 'abcd\refgh123\n' | bash "$SR" add --ticket tick-a >/dev/null 2>&1 || rc=$?
check embedded-cr-add-exit "$rc" "64"

# 13. Pre-existing loose-mode registry tightened to 0600 on add.
chmod 644 "$STATE/secrets.tsv"
printf '%s\n' 'loose-mode-secret-1' | bash "$SR" add --ticket tick-a >/dev/null 2>&1
check loose-mode-tightened "$(stat -c '%a' "$STATE/secrets.tsv")" "600"

# 14. record-verdict redactor failure is fail-closed (audit-p0 A1):
# selective PATH shim fails awk only for the registry scan (secrets.tsv),
# so the real redactor exits nonzero while record-verdict's own dispatch-
# log awk check still passes. Expect die 64 and NO verdict row appended.
printf '1700000200\t2026-12-01T01:00:00Z\taudits\tplan\topencode-go/muse-ember-1.1\thigh\ttick-rv-fail\tresearch\t\n' >>"$RV_STATE/dispatch-log.tsv"
printf '%s\n' 'verdict-fail-secret-1' | OPENCODE_EXEC_STATE="$RV_STATE" bash "$SR" add --ticket tick-rv-fail >/dev/null 2>&1
_rv_rows_before="$(wc -l <"$RV_STATE/verdicts.tsv" | tr -d ' ')"
mkdir -p "$TMP/rv-shim"
_real_awk_rv="$(command -v awk)"
{
  printf '#!/bin/sh\n'
  printf 'case " $* " in *secrets.tsv*) echo shim-awk-boom >&2; exit 1;; esac\n'
  printf 'exec "%s" "$@"\n' "$_real_awk_rv"
} >"$TMP/rv-shim/awk"
chmod +x "$TMP/rv-shim/awk"
rc=0
PATH="$TMP/rv-shim:$PATH" ROLE_SCOPE_ALLOW_TESTS=1 OPENCODE_EXEC_STATE="$RV_STATE" bash "$HERE/record-verdict.sh" \
  --ticket tick-rv-fail --audit-ref 1700000200 --path 'tests/**' \
  --note 'leak verdict-fail-secret-1 end' >"$TMP/rv-fail-out" 2>"$TMP/rv-fail-err" || rc=$?
check record-verdict-redact-fail-exit "$rc" "64"
assert_present record-verdict-redact-fail-msg 'secret redaction failed' "$TMP/rv-fail-err"
check record-verdict-redact-fail-row-count "$(wc -l <"$RV_STATE/verdicts.tsv" | tr -d ' ')" "$_rv_rows_before"
assert_absent record-verdict-redact-fail-no-row 'tick-rv-fail' "$RV_STATE/verdicts.tsv"

echo "---"
echo "passed: $pass, failed expectations: $fail"
[ "$fail" -eq 0 ]
