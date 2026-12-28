#!/usr/bin/env bash
# Offline tests for scripts/env-lib.sh (env files parsed as data).
# Shared fixtures in scripts/env-fixtures/ are asserted by this suite and by
# scripts/ticket-lib.test.sh (Python mirror in ticket_lib.py).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FIX="$HERE/env-fixtures"
TMP="$(mktemp -d /tmp/env-lib-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
not_ok() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else not_ok "$1 (got '$2' want '$3')"; fi; }

# 1. Good shared fixture: every rule asserted, values intact/unexpanded.
rc=0
(
  . "$HERE/env-lib.sh"
  load_env_file "$FIX/good.fixture"
  printf '%s\n' "$PLAIN" "$EXPORTED" "$DOUBLE_QUOTED" "$SINGLE_QUOTED" \
    "$EQUALS_VALUE" "[$EMPTY_VALUE]" "$LITERAL_DOLLAR" "$BRACED" \
    "$UNBALANCED" "$CRLF_LINE" "$QUOTED_CRLF" "$NO_FINAL_NEWLINE" >"$TMP/vals"
  if [ -n "${SKIPPED_LEADING:-}" ]; then echo SET-SNAPSHOT >>"$TMP/vals"; else echo UNSET >>"$TMP/vals"; fi
  # Exported to child processes, not just shell variables.
  NEWTOKEN="$PLAIN" env | grep '^PLAIN=' >>"$TMP/vals" || true
  declare -p PLAIN | grep -q '^declare -x' && echo EXPORTED_YES >>"$TMP/vals"
) 2>"$TMP/good.err" || rc=$?
eq good-rc "$rc" "0"
{
  printf '%s\n' 'plain-value' 'exported-value' 'hello world' 'single quoted' \
    'a=b=c' '[]' '$100' '${HOME}' '"unterminated' 'crlf-value' 'crlf quoted' \
    'tail' 'UNSET' 'PLAIN=plain-value' 'EXPORTED_YES'
} >"$TMP/vals.want"
if cmp -s "$TMP/vals.want" "$TMP/vals"; then ok good-values; else not_ok good-values; diff "$TMP/vals.want" "$TMP/vals" || true; fi

# 1b. Precedence pin (shell side): file value WINS over preset environment
# (gh-agent.env must override harness env; python side keeps setdefault —
# divergence documented in both headers, pinned in ticket-lib.test.sh).
rc=0
(
  PLAIN=preset
  export PLAIN
  . "$HERE/env-lib.sh"
  load_env_file "$FIX/good.fixture"
  [ "$PLAIN" = "plain-value" ] && echo FILE_WINS || echo PRESET_WON
) >"$TMP/prec.out" 2>"$TMP/prec.err" || rc=$?
eq precedence-rc "$rc" "0"
eq precedence-file-wins "$(cat "$TMP/prec.out")" "FILE_WINS"

# 2. Bad fixtures: rc!=0, stderr names line+key, never the value, and the
#    substitution payload is never executed.
pwn="$PWD/env-lib-pwned-marker"
for name in substitution backtick key-space key-digit; do
  f="$FIX/bad-$name.fixture"
  rc=0
  (
    . "$HERE/env-lib.sh"
    load_env_file "$f"
  ) >"$TMP/bad.out" 2>"$TMP/bad.err" || rc=$?
  if [ "$rc" -ne 0 ]; then ok "bad-$name-rc"; else not_ok "bad-$name-rc"; fi
  case "$(cat "$TMP/bad.err")" in
    *"line 2"*) ok "bad-$name-line-number" ;;
    *) not_ok "bad-$name-line-number"; cat "$TMP/bad.err" ;;
  esac
  case "$name" in
    substitution)
      case "$(cat "$TMP/bad.err")" in *BAD_SUB*) ok bad-substitution-key ;; *) not_ok bad-substitution-key; cat "$TMP/bad.err" ;; esac
      if grep -qF 'touch env-lib-pwned-marker' "$TMP/bad.err"; then not_ok bad-substitution-no-value-leak; else ok bad-substitution-no-value-leak; fi
      if [ -e "$pwn" ] || [ -e env-lib-pwned-marker ]; then not_ok substitution-not-executed; else ok substitution-not-executed; fi ;;
    backtick)
      case "$(cat "$TMP/bad.err")" in *BAD_BT*) ok bad-backtick-key ;; *) not_ok bad-backtick-key; cat "$TMP/bad.err" ;; esac
      if grep -qF 'touch env-lib-pwned-marker' "$TMP/bad.err"; then not_ok bad-backtick-no-value-leak; else ok bad-backtick-no-value-leak; fi ;;
    key-space)
      case "$(cat "$TMP/bad.err")" in *"BAD KEY"*) ok bad-key-space-key ;; *) not_ok bad-key-space-key; cat "$TMP/bad.err" ;; esac
      if grep -qF 'value-marker-space' "$TMP/bad.err"; then not_ok bad-key-space-no-value-leak; else ok bad-key-space-no-value-leak; fi ;;
    key-digit)
      case "$(cat "$TMP/bad.err")" in *"1BAD"*) ok bad-key-digit-key ;; *) not_ok bad-key-digit-key; cat "$TMP/bad.err" ;; esac
      if grep -qF 'value-marker-digit' "$TMP/bad.err"; then not_ok bad-key-digit-no-value-leak; else ok bad-key-digit-no-value-leak; fi ;;
  esac
done

# 3. Missing / unreadable file: rc!=0, names the file.
rc=0
( . "$HERE/env-lib.sh"; load_env_file "$TMP/does-not-exist.env" ) >"$TMP/miss.out" 2>"$TMP/miss.err" || rc=$?
if [ "$rc" -ne 0 ]; then ok missing-rc; else not_ok missing-rc; fi
if grep -qF 'does-not-exist.env' "$TMP/miss.err"; then ok missing-named; else not_ok missing-named; cat "$TMP/miss.err"; fi

# 3b. Shared parity fixtures (mirrored by ticket-lib.test.sh section 7):
#    duplicate keys last-wins; lone CR is data, not a separator.
rc=0
(
  . "$HERE/env-lib.sh"
  load_env_file "$FIX/duplicate.fixture"
  printf '%s\n' "$PARITY_DUP" >"$TMP/dup.vals"
  load_env_file "$FIX/lone-cr.fixture"
  printf '%s' "$LONE_CR_VALUE" >"$TMP/lone.vals"
  printf '%s\n' "$LONE_CR_NEXT" >"$TMP/lone-next.vals"
) 2>"$TMP/parity.err" || rc=$?
eq parity-rc "$rc" "0"
eq parity-duplicate-last-wins "$(cat "$TMP/dup.vals")" "second-value"
printf 'before\rafter' >"$TMP/lone.want"
if cmp -s "$TMP/lone.want" "$TMP/lone.vals"; then ok parity-lone-cr-data; else not_ok parity-lone-cr-data; fi
eq parity-lone-cr-next-line "$(cat "$TMP/lone-next.vals")" "next-value"

# 4. No '=' line fails (line number only).
printf '%s\n' 'NO_EQUALS_LINE_HERE' >"$TMP/noeq.env"
rc=0
( . "$HERE/env-lib.sh"; load_env_file "$TMP/noeq.env" ) >"$TMP/noeq.out" 2>"$TMP/noeq.err" || rc=$?
if [ "$rc" -ne 0 ] && grep -qF 'line 1' "$TMP/noeq.err"; then ok no-equals-rejected; else not_ok no-equals-rejected; cat "$TMP/noeq.err"; fi

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
