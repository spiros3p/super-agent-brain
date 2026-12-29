#!/usr/bin/env bash
# Offline tests for scripts/brief-fence.sh: local files only, no network.
# Covers fence roundtrip, interior tamper, token flip, unclosed begin,
# end without begin, label mismatch, no-marker passthrough, stdin
# validation, token shape, usage/missing-file exits.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FENCE="$HERE/brief-fence.sh"

TMP="$(mktemp -d /tmp/brief-fence-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi; }
has() { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 (missing: $3 in $2)"; fi; }
lacks() { if grep -qF -- "$3" "$2"; then bad "$1 (unexpected: $3 in $2)"; else ok "$1"; fi; }

rc=0
run_fence() { # <args...>: sets rc, writes $TMP/out $TMP/err
  rc=0
  bash "$FENCE" "$@" >"$TMP/out" 2>"$TMP/err" || rc=$?
}
run_validate_stdin() { # <file>: validate via stdin, sets rc
  rc=0
  bash "$FENCE" --validate - <"$1" >"$TMP/out" 2>"$TMP/err" || rc=$?
}

printf 'hello fence\nsecond line\n' >"$TMP/plain.txt"

# Roundtrip: fence output validates clean (file and stdin forms).
run_fence demo "$TMP/plain.txt"
eq "fence-exit-0" "$rc" "0"
cp "$TMP/out" "$TMP/fenced.txt"
run_validate_stdin "$TMP/fenced.txt"
eq "stdin-roundtrip-validates-0" "$rc" "0"
run_fence --validate "$TMP/fenced.txt"
eq "file-roundtrip-validates-0" "$rc" "0"

# Token shape: exactly 20 lowercase hex chars on both marker lines.
_tok="$(sed -n 's/^----- begin demo \([0-9a-f]*\) -----$/\1/p' "$TMP/fenced.txt")"
if [[ "$_tok" =~ ^[0-9a-f]{20}$ ]]; then ok "token-shape-20hex"; else bad "token-shape-20hex (got '$_tok')"; fi
eq "token-is-sha256-prefix" "$_tok" "$(sha256sum "$TMP/plain.txt" | cut -c1-20)"
# Interior bytes verbatim between the markers.
if [ "$(sed -n '/^----- begin /{n;p;q}' "$TMP/fenced.txt")" = "hello fence" ] \
    && [ "$(sed -n '/^second line$/p' "$TMP/fenced.txt")" = "second line" ]; then
  ok "interior-verbatim"
else
  bad "interior-verbatim"
fi

# Tamper one interior byte -> exit 1 class token-mismatch, no content echo.
sed 's/second line/second LINE/' "$TMP/fenced.txt" >"$TMP/tampered.txt"
run_fence --validate "$TMP/tampered.txt"
eq "tamper-interior-exit-1" "$rc" "1"
has "tamper-names-label-class" "$TMP/err" "label=demo class=token-mismatch"
lacks "tamper-no-content-echo" "$TMP/err" "second LINE"

# Flip one token hex char (both markers stay consistent) -> exit 1.
_tok_bad="$(printf '%s' "${_tok:0:19}"; [ "${_tok:19:1}" = "0" ] && printf '1' || printf '0')"
sed "s/$_tok/$_tok_bad/g" "$TMP/fenced.txt" >"$TMP/tokenflip.txt"
run_fence --validate "$TMP/tokenflip.txt"
eq "token-flip-exit-1" "$rc" "1"
has "token-flip-class" "$TMP/err" "class=token-mismatch"

# Unclosed begin -> exit 1 class unclosed-begin.
grep -v '^----- end ' "$TMP/fenced.txt" >"$TMP/unclosed.txt"
run_fence --validate "$TMP/unclosed.txt"
eq "unclosed-exit-1" "$rc" "1"
has "unclosed-class" "$TMP/err" "class=unclosed-begin"

# End without begin -> exit 1 class end-without-begin.
grep '^----- end ' "$TMP/fenced.txt" >"$TMP/lonely-end.txt"
run_fence --validate "$TMP/lonely-end.txt"
eq "end-without-begin-exit-1" "$rc" "1"
has "end-without-begin-class" "$TMP/err" "class=end-without-begin"

# Label mismatch between begin and end -> exit 1 class label-mismatch.
sed 's/^----- end demo /----- end other /' "$TMP/fenced.txt" >"$TMP/labelmismatch.txt"
run_fence --validate "$TMP/labelmismatch.txt"
eq "label-mismatch-exit-1" "$rc" "1"
has "label-mismatch-class" "$TMP/err" "class=label-mismatch"

# Begin/end token disagreement -> exit 1 class token-mismatch.
sed "s/^----- end demo $_tok /----- end demo ${_tok_bad} /" "$TMP/fenced.txt" >"$TMP/tokendisagree.txt"
run_fence --validate "$TMP/tokendisagree.txt"
eq "token-disagree-exit-1" "$rc" "1"
has "token-disagree-class" "$TMP/err" "class=token-mismatch"

# No markers at all -> exit 0 (opt-in quoting).
printf 'plain brief text\nno fences here\n' >"$TMP/nofence.txt"
run_fence --validate "$TMP/nofence.txt"
eq "no-markers-exit-0" "$rc" "0"

# Fence in the middle of a larger brief validates; two fences too.
{ printf 'orders first\n'; cat "$TMP/fenced.txt"; printf 'orders after\n'; } >"$TMP/embedded.txt"
run_fence --validate "$TMP/embedded.txt"
eq "embedded-fence-exit-0" "$rc" "0"
{ cat "$TMP/fenced.txt"; printf 'between\n'; cat "$TMP/fenced.txt"; } >"$TMP/twofences.txt"
run_fence --validate "$TMP/twofences.txt"
eq "two-fences-exit-0" "$rc" "0"

# No-trailing-newline source still roundtrips.
printf 'no trailing newline' >"$TMP/nonl.txt"
run_fence demo "$TMP/nonl.txt"
eq "nonl-fence-exit-0" "$rc" "0"
cp "$TMP/out" "$TMP/nonl-fenced.txt"
run_fence --validate "$TMP/nonl-fenced.txt"
eq "nonl-roundtrip-exit-0" "$rc" "0"

# Usage / infra exits are 2 (fail-closed), never 1.
run_fence demo "$TMP/does-not-exist.txt"
eq "missing-file-exit-2" "$rc" "2"
run_fence --validate "$TMP/does-not-exist.txt"
eq "validate-missing-file-exit-2" "$rc" "2"
run_fence 'bad label!' "$TMP/plain.txt"
eq "bad-label-exit-2" "$rc" "2"
run_fence
eq "no-args-exit-2" "$rc" "2"
run_fence --validate
eq "validate-no-file-exit-2" "$rc" "2"

# Exact interior binding (S2 fix): one extra blank line before the end
# marker changes the interior bytes -> token-mismatch exit 1.
awk '/^----- end /{print ""} {print}' "$TMP/fenced.txt" >"$TMP/blankline.txt"
run_fence --validate "$TMP/blankline.txt"
eq "blank-line-before-end-exit-1" "$rc" "1"
has "blank-line-class" "$TMP/err" "class=token-mismatch"

# Exact binding the other way: interior with its trailing newline
# removed (end marker glued to the last interior line) fails too.
{ printf -- '----- begin demo %s -----\n' "$_tok"; printf 'hello fence\nsecond line'; printf -- '----- end demo %s -----\n' "$_tok"; } >"$TMP/notrail.txt"
run_fence --validate "$TMP/notrail.txt"
eq "removed-trailing-newline-exit-1" "$rc" "1"

# Malformed marker: raw marker text is never echoed — an invalid label
# collapses to label=? and secret-like text stays out of stderr.
printf -- '----- begin s3cr3t-value!! abcdef0123456789abcd -----\ninterior\n' >"$TMP/malformed.txt"
run_fence --validate "$TMP/malformed.txt"
eq "malformed-marker-exit-1" "$rc" "1"
has "malformed-label-question" "$TMP/err" "label=? class=malformed-marker"
lacks "malformed-secret-not-echoed" "$TMP/err" "s3cr3t"

# Charset-valid secret-like labels on malformed markers must not leak
# either: label is always '?' (no fence open), never raw marker text.
printf -- '----- begin SECRET_TOKEN_12345 nothex -----\ninterior\n' >"$TMP/malformed2.txt"
run_fence --validate "$TMP/malformed2.txt"
eq "malformed-charset-secret-exit-1" "$rc" "1"
has "malformed-charset-secret-label-question" "$TMP/err" "label=? class=malformed-marker"
lacks "malformed-charset-secret-not-echoed" "$TMP/err" "SECRET_TOKEN_12345"
printf -- '----- begin ghp_1234567890abcdefghij nothex -----\ninterior\n' >"$TMP/malformed3.txt"
run_fence --validate "$TMP/malformed3.txt"
eq "malformed-ghp-exit-1" "$rc" "1"
has "malformed-ghp-label-question" "$TMP/err" "label=? class=malformed-marker"
lacks "malformed-ghp-not-echoed" "$TMP/err" "ghp_1234567890abcdefghij"

# Missing sha256sum -> exit 2 fail-closed (bindir symlinks everything
# the script needs except sha256sum itself).
mkdir -p "$TMP/nosha-bin"
for _bin in bash awk cat tail; do
  ln -s "$(command -v "$_bin")" "$TMP/nosha-bin/$_bin"
done
rc=0
PATH="$TMP/nosha-bin" bash "$FENCE" demo "$TMP/plain.txt" >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "missing-sha256sum-exit-2" "$rc" "2"
has "missing-sha256sum-named" "$TMP/err" "sha256sum not found"

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
