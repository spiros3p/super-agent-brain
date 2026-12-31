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

# 15. B1 encrypt roundtrip: plaintext add -> encrypt -> redact redacts ->
#     plaintext gone; encrypt idempotent; neither-file is a pass.
ENC_STATE="$TMP/enc-state"; mkdir -p "$ENC_STATE"
XDG_CFG="$TMP/xdg"; mkdir -p "$XDG_CFG/regtest"
printf '%s\n' 'fixture-key-material-1' >"$XDG_CFG/regtest/registry.key"; chmod 600 "$XDG_CFG/regtest/registry.key"
printf '%s\n' 'enc-secret-alpha-1' | OPENCODE_EXEC_STATE="$ENC_STATE" bash "$SR" add --ticket enc-a >/dev/null 2>&1
rc=0
OPENCODE_EXEC_STATE="$ENC_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest \
  bash "$SR" encrypt >"$TMP/enc-out" 2>"$TMP/enc-err" || rc=$?
check encrypt-exit "$rc" "0"
if [ ! -e "$ENC_STATE/secrets.tsv" ]; then pass=$((pass+1)); printf 'ok   %s\n' "encrypt-plaintext-gone"; else fail=$((fail+1)); printf 'FAIL %s\n' "encrypt-plaintext-gone"; fi
check encrypt-mode "$(stat -c '%a' "$ENC_STATE/secrets.tsv.enc")" "600"
assert_present encrypt-rm-note 'removed plaintext' "$TMP/enc-err"
assert_present encrypt-rm-word 'rm (unlink' "$TMP/enc-err"
out="$(printf 'x enc-secret-alpha-1 y\n' | OPENCODE_EXEC_STATE="$ENC_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest bash "$SR" redact --all)"
check encrypt-redact-still-works "$out" 'x [REDACTED] y'
assert_absent encrypt-ciphertext-no-secret 'enc-secret-alpha-1' "$ENC_STATE/secrets.tsv.enc"
rc=0
OPENCODE_EXEC_STATE="$ENC_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest \
  bash "$SR" encrypt >"$TMP/enc2-out" 2>"$TMP/enc2-err" || rc=$?
check encrypt-idempotent-exit "$rc" "0"
assert_present encrypt-idempotent-msg 'already encrypted' "$TMP/enc2-err"
rc=0
OPENCODE_EXEC_STATE="$TMP/empty-state" XDG_CONFIG_HOME="$TMP/xdg-nowhere" WORKSPACE_SLUG=regtest \
  bash "$SR" encrypt >"$TMP/enc3-out" 2>"$TMP/enc3-err" || rc=$?
check encrypt-nothing-exit "$rc" "0"
assert_present encrypt-nothing-msg 'nothing to encrypt' "$TMP/enc3-err"

# 15b. Both-files trap: plaintext recreated next to .enc -> encrypt dies
#      64 loudly with both files intact (never silent no-op, never
#      auto-delete); enc-mode redact still ignores the plaintext.
BOTH_STATE="$TMP/both-state"; mkdir -p "$BOTH_STATE"
printf '%s\n' 'both-secret-alpha-1' | OPENCODE_EXEC_STATE="$BOTH_STATE" bash "$SR" add --ticket both-a >/dev/null 2>&1
rc=0
OPENCODE_EXEC_STATE="$BOTH_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest \
  bash "$SR" encrypt >/dev/null 2>&1 || rc=$?
check both-setup-encrypt-exit "$rc" "0"
printf '1700000300\tboth-bogus\tboth-plain-only-1\n' >"$BOTH_STATE/secrets.tsv"; chmod 600 "$BOTH_STATE/secrets.tsv"
cp "$BOTH_STATE/secrets.tsv.enc" "$TMP/both-enc-before"
cp "$BOTH_STATE/secrets.tsv" "$TMP/both-plain-before"
rc=0
OPENCODE_EXEC_STATE="$BOTH_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest \
  bash "$SR" encrypt >"$TMP/both-enc-out" 2>"$TMP/both-enc-err" || rc=$?
check both-present-encrypt-exit "$rc" "64"
assert_present both-present-encrypt-msg 'both plaintext and encrypted registry exist' "$TMP/both-enc-err"
assert_present both-present-encrypt-rm-msg 'rm plaintext manually' "$TMP/both-enc-err"
if cmp -s "$TMP/both-enc-before" "$BOTH_STATE/secrets.tsv.enc"; then pass=$((pass+1)); printf 'ok   %s\n' "both-present-enc-intact"; else fail=$((fail+1)); printf 'FAIL %s\n' "both-present-enc-intact"; fi
if cmp -s "$TMP/both-plain-before" "$BOTH_STATE/secrets.tsv"; then pass=$((pass+1)); printf 'ok   %s\n' "both-present-plain-intact"; else fail=$((fail+1)); printf 'FAIL %s\n' "both-present-plain-intact"; fi
out="$(printf 'both-secret-alpha-1 both-plain-only-1\n' | OPENCODE_EXEC_STATE="$BOTH_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest bash "$SR" redact --all)"
check both-present-redact-ignores-plaintext "$out" '[REDACTED] both-plain-only-1'
rm -f "$BOTH_STATE/secrets.tsv"

# 16. Encrypted-mode add + redact (keyfile fixture, plaintext never returns).
rc=0
printf '%s\n' 'enc-secret-beta-22' | OPENCODE_EXEC_STATE="$ENC_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest \
  bash "$SR" add --ticket enc-b >"$TMP/encadd-out" 2>"$TMP/encadd-err" || rc=$?
check enc-add-exit "$rc" "0"
assert_absent enc-add-no-secret 'enc-secret-beta-22' "$TMP/encadd-out"
assert_absent enc-add-err-no-secret 'enc-secret-beta-22' "$TMP/encadd-err"
if [ ! -e "$ENC_STATE/secrets.tsv" ]; then pass=$((pass+1)); printf 'ok   %s\n' "enc-add-no-plaintext"; else fail=$((fail+1)); printf 'FAIL %s\n' "enc-add-no-plaintext"; fi
out="$(printf 'enc-secret-alpha-1 enc-secret-beta-22\n' | OPENCODE_EXEC_STATE="$ENC_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest bash "$SR" redact --all)"
check enc-redact-both "$out" '[REDACTED] [REDACTED]'

# 17. Missing keyfile in encrypted mode: die 64 on BOTH add and redact.
rc=0
printf '%s\n' 'enc-secret-gamma-3' | OPENCODE_EXEC_STATE="$ENC_STATE" XDG_CONFIG_HOME="$TMP/xdg-missing" WORKSPACE_SLUG=regtest \
  bash "$SR" add --ticket enc-c >"$TMP/mk-add-out" 2>"$TMP/mk-add-err" || rc=$?
check missing-key-add-exit "$rc" "64"
assert_present missing-key-add-msg 'keyfile missing' "$TMP/mk-add-err"
check missing-key-add-stdout-empty "$(wc -c <"$TMP/mk-add-out" | tr -d ' ')" "0"
rc=0
printf 'enc-secret-alpha-1\n' | OPENCODE_EXEC_STATE="$ENC_STATE" XDG_CONFIG_HOME="$TMP/xdg-missing" WORKSPACE_SLUG=regtest \
  bash "$SR" redact --all >"$TMP/mk-red-out" 2>"$TMP/mk-red-err" || rc=$?
check missing-key-redact-exit "$rc" "64"
assert_present missing-key-redact-msg 'keyfile missing' "$TMP/mk-red-err"
check missing-key-redact-stdout-empty "$(wc -c <"$TMP/mk-red-out" | tr -d ' ')" "0"

# 17b. encrypt with missing keyfile: die 64, plaintext kept, no .enc.
PLAIN2_STATE="$TMP/plain2-state"; mkdir -p "$PLAIN2_STATE"
printf '%s\n' 'plain2-secret-999' | OPENCODE_EXEC_STATE="$PLAIN2_STATE" bash "$SR" add --ticket p2 >/dev/null 2>&1
rc=0
OPENCODE_EXEC_STATE="$PLAIN2_STATE" XDG_CONFIG_HOME="$TMP/xdg-missing" WORKSPACE_SLUG=regtest \
  bash "$SR" encrypt >"$TMP/mk-enc-out" 2>"$TMP/mk-enc-err" || rc=$?
check missing-key-encrypt-exit "$rc" "64"
if [ -f "$PLAIN2_STATE/secrets.tsv" ] && [ ! -e "$PLAIN2_STATE/secrets.tsv.enc" ]; then pass=$((pass+1)); printf 'ok   %s\n' "missing-key-encrypt-keeps-plaintext"; else fail=$((fail+1)); printf 'FAIL %s\n' "missing-key-encrypt-keeps-plaintext"; fi

# 18. openssl-absent PATH shim (restricted bin dir, no openssl symlink):
#     encrypted mode dies 64; plaintext legacy works + WARNs.
REAL_BASH_SR="$(command -v bash)"
NOOSSL_BIN="$TMP/no-ossl-bin"; mkdir -p "$NOOSSL_BIN"
for _tool in awk basename cat chmod cmp cp cut date dirname flock grep head mkdir mktemp mv od rm sed sort tail tr wc touch; do
  _src="$(command -v "$_tool" || true)"
  [ -n "$_src" ] && ln -s "$_src" "$NOOSSL_BIN/$_tool"
done
rc=0
printf '%s\n' 'enc-secret-delta-4' | PATH="$NOOSSL_BIN" OPENCODE_EXEC_STATE="$ENC_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest \
  "$REAL_BASH_SR" "$SR" add --ticket enc-d >"$TMP/noossl-add-out" 2>"$TMP/noossl-add-err" || rc=$?
check no-openssl-enc-add-exit "$rc" "64"
assert_present no-openssl-enc-add-msg 'openssl missing' "$TMP/noossl-add-err"
rc=0
printf 'enc-secret-alpha-1\n' | PATH="$NOOSSL_BIN" OPENCODE_EXEC_STATE="$ENC_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest \
  "$REAL_BASH_SR" "$SR" redact --all >"$TMP/noossl-red-out" 2>"$TMP/noossl-red-err" || rc=$?
check no-openssl-enc-redact-exit "$rc" "64"
check no-openssl-enc-redact-stdout-empty "$(wc -c <"$TMP/noossl-red-out" | tr -d ' ')" "0"
PLAIN3_STATE="$TMP/plain3-state"; mkdir -p "$PLAIN3_STATE"
rc=0
printf '%s\n' 'plain3-secret-888' | PATH="$NOOSSL_BIN" OPENCODE_EXEC_STATE="$PLAIN3_STATE" \
  "$REAL_BASH_SR" "$SR" add --ticket p3 >"$TMP/noossl-plain-out" 2>"$TMP/noossl-plain-err" || rc=$?
check no-openssl-plain-add-exit "$rc" "0"
assert_present no-openssl-plain-warn 'WARN: openssl not found' "$TMP/noossl-plain-err"
out="$(printf 'plain3-secret-888\n' | PATH="$NOOSSL_BIN" OPENCODE_EXEC_STATE="$PLAIN3_STATE" "$REAL_BASH_SR" "$SR" redact --all 2>/dev/null)"
check no-openssl-plain-redact "$out" '[REDACTED]'

# 19. rekey: missing new keyfile leaves .enc intact; success installs new
#     key (0600) and redaction works under it; .enc bytes change.
NEWKEY="$TMP/new.registry.key"
printf '%s\n' 'fixture-key-material-2' >"$NEWKEY"; chmod 600 "$NEWKEY"
cp "$ENC_STATE/secrets.tsv.enc" "$TMP/enc-before-rekey"
rc=0
OPENCODE_EXEC_STATE="$ENC_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest \
  bash "$SR" rekey --keyfile "$TMP/no-such-key" >"$TMP/rekey-bad-out" 2>"$TMP/rekey-bad-err" || rc=$?
check rekey-missing-newkey-exit "$rc" "64"
if cmp -s "$TMP/enc-before-rekey" "$ENC_STATE/secrets.tsv.enc"; then pass=$((pass+1)); printf 'ok   %s\n' "rekey-fail-enc-intact"; else fail=$((fail+1)); printf 'FAIL %s\n' "rekey-fail-enc-intact"; fi
rc=0
OPENCODE_EXEC_STATE="$ENC_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest \
  bash "$SR" rekey --keyfile "$NEWKEY" >"$TMP/rekey-out" 2>"$TMP/rekey-err" || rc=$?
check rekey-exit "$rc" "0"
if cmp -s "$TMP/enc-before-rekey" "$ENC_STATE/secrets.tsv.enc"; then fail=$((fail+1)); printf 'FAIL %s\n' "rekey-enc-changed"; else pass=$((pass+1)); printf 'ok   %s\n' "rekey-enc-changed"; fi
assert_present rekey-key-installed 'fixture-key-material-2' "$XDG_CFG/regtest/registry.key"
check rekey-key-mode "$(stat -c '%a' "$XDG_CFG/regtest/registry.key")" "600"
if [ ! -e "$ENC_STATE/secrets.tsv" ]; then pass=$((pass+1)); printf 'ok   %s\n' "rekey-no-plaintext"; else fail=$((fail+1)); printf 'FAIL %s\n' "rekey-no-plaintext"; fi
out="$(printf 'enc-secret-alpha-1 enc-secret-beta-22\n' | OPENCODE_EXEC_STATE="$ENC_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest bash "$SR" redact --all)"
check rekey-redact-under-new-key "$out" '[REDACTED] [REDACTED]'

# 19b. Rekey with unwritable key dir: pre-staging the new keyfile temp
#      fails BEFORE the .enc swap -> exit 64, .enc sha256 unchanged,
#      old key still installed and redacting (registry not bricked).
# (v1s4 F19) Permission-denial fixture: uid 0 ignores the chmod 500 dir,
# so the rekey would succeed. Explicit SKIP as root (no counts).
if [ "$(id -u)" -eq 0 ]; then
  echo "SKIP: rekey-unwritable-* (uid 0 bypasses permission fixtures)"
else
NEWKEY2="$TMP/new2.registry.key"
printf '%s\n' 'fixture-key-material-3' >"$NEWKEY2"; chmod 600 "$NEWKEY2"
_before_sha="$(sha256sum "$ENC_STATE/secrets.tsv.enc" | cut -d' ' -f1)"
chmod 500 "$XDG_CFG/regtest"
rc=0
OPENCODE_EXEC_STATE="$ENC_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest \
  bash "$SR" rekey --keyfile "$NEWKEY2" >"$TMP/rekey-uw-out" 2>"$TMP/rekey-uw-err" || rc=$?
chmod 700 "$XDG_CFG/regtest"
check rekey-unwritable-exit "$rc" "64"
_after_sha="$(sha256sum "$ENC_STATE/secrets.tsv.enc" | cut -d' ' -f1)"
check rekey-unwritable-enc-sha-unchanged "$_after_sha" "$_before_sha"
assert_present rekey-unwritable-oldkey-intact 'fixture-key-material-2' "$XDG_CFG/regtest/registry.key"
assert_absent rekey-unwritable-no-staged-key 'fixture-key-material-3' "$XDG_CFG/regtest/registry.key"
out="$(printf 'enc-secret-alpha-1 enc-secret-beta-22\n' | OPENCODE_EXEC_STATE="$ENC_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest bash "$SR" redact --all)"
check rekey-unwritable-oldkey-redact "$out" '[REDACTED] [REDACTED]'
fi

# 20. Tamper (documented, detection NOT asserted): flip one ciphertext
#     byte past the salt header. openssl enc is unauthenticated, so the
#     defined behavior is: decrypt proceeds, garbage rows are skipped by
#     the existing NF>=3 row parser, redact exits 0 (no crash). Padding
#     lives in the untouched final block, so decryption succeeds here.
python3 - "$ENC_STATE/secrets.tsv.enc" <<'PY'
import sys
p = sys.argv[1]
b = bytearray(open(p, "rb").read())
b[20] ^= 0xFF
open(p, "wb").write(bytes(b))
PY
rc=0
printf 'hello world\n' | OPENCODE_EXEC_STATE="$ENC_STATE" XDG_CONFIG_HOME="$XDG_CFG" WORKSPACE_SLUG=regtest \
  bash "$SR" redact --all >"$TMP/tamper-out" 2>"$TMP/tamper-err" || rc=$?
check tamper-no-crash-exit "$rc" "0"

echo "---"
echo "passed: $pass, failed expectations: $fail"
[ "$fail" -eq 0 ]
