#!/usr/bin/env bash
# Tests for scripts/executor-preflight.sh. Hermetic: stubs gh/node/npm.
# Run: bash scripts/executor-preflight.test.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREFLIGHT="$HERE/executor-preflight.sh"

TMP="$(mktemp -d /tmp/executor-preflight-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

# Stub bin: gh/node/npm succeed by default.
STUB="$TMP/stubbin"
mkdir -p "$STUB"
for cmd in gh node npm; do
  printf '#!/usr/bin/env bash\nexit 0\n' >"$STUB/$cmd"
  chmod +x "$STUB/$cmd"
done
export PATH="$STUB:$PATH"

PASS=0; FAIL_COUNT=0
expect_pass() { # <name> <args...>
  local name="$1"; shift
  if bash "$PREFLIGHT" "$@" >/dev/null 2>"$TMP/$name.err"; then
    echo "ok: $name (pass as expected)"; PASS=$((PASS+1))
  else
    echo "NOT OK: $name should PASS but failed:"; cat "$TMP/$name.err"; FAIL_COUNT=$((FAIL_COUNT+1))
  fi
}
expect_fail() { # <name> [pattern] <args...>
  local name="$1" pat="$2"; shift 2
  if bash "$PREFLIGHT" "$@" >"$TMP/$name.out" 2>&1; then
    echo "NOT OK: $name should FAIL but passed"; FAIL_COUNT=$((FAIL_COUNT+1))
  else
    if [ -n "$pat" ] && ! grep -qF -- "$pat" "$TMP/$name.out"; then
      echo "NOT OK: $name failed without message [$pat]:"; cat "$TMP/$name.out"; FAIL_COUNT=$((FAIL_COUNT+1))
    else
      echo "ok: $name (failed as expected)"; PASS=$((PASS+1))
    fi
  fi
}

# Main dir without package.json: node_modules check skipped.
WT1="$TMP/wt1"
git init -q "$WT1" 2>/dev/null
# Main dir with package.json, missing node_modules -> fail.
WT2="$TMP/wt2"
git init -q "$WT2" 2>/dev/null
printf '{"name":"x"}\n' >"$WT2/package.json"
# Main dir with package.json + node_modules -> pass.
WT3="$TMP/wt3"
git init -q "$WT3" 2>/dev/null
printf '{"name":"x"}\n' >"$WT3/package.json"
mkdir -p "$WT3/node_modules"
# Plain dir, not a git checkout.
NOTWT="$TMP/notwt"
mkdir -p "$NOTWT"

# 1. --help passes
expect_pass "help" --help
# 2. missing --dir fails
expect_fail "no-dir" "--dir is required"
# 3. nonexistent dir fails
expect_fail "missing-dir" "no such directory" --dir "$TMP/nope"
# 4. non-checkout dir fails
expect_fail "not-checkout" "not a git checkout" --dir "$NOTWT"
# 5. unknown flag fails
expect_fail "unknown-flag" "unknown flag" --dir "$WT1" --bogus
# 6. main dir without package.json passes (stubs green)
expect_pass "no-pkgjson" --dir "$WT1"
# 7. package.json without node_modules fails
expect_fail "missing-nodemodules" "node_modules" --dir "$WT2"
# 8. package.json with node_modules passes
expect_pass "nodemodules-ok" --dir "$WT3"
# 9. gh auth failure fails (fail-closed)
printf '#!/usr/bin/env bash\nexit 1\n' >"$STUB/gh"
chmod +x "$STUB/gh"
expect_fail "gh-auth-fail" "gh auth" --dir "$WT1"
# restore gh stub green for remaining cases
printf '#!/usr/bin/env bash\nexit 0\n' >"$STUB/gh"
chmod +x "$STUB/gh"
# 10. node missing fails
printf '#!/usr/bin/env bash\nexit 1\n' >"$STUB/node"
chmod +x "$STUB/node"
expect_fail "node-fail" "node" --dir "$WT1"

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
