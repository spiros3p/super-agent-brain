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
# restore node stub green for the per-repo verify cases below
printf '#!/usr/bin/env bash\nexit 0\n' >"$STUB/node"
chmod +x "$STUB/node"

# 11. conf-lib slugify + first-'=' value parsing (audit-p0 B7 unit cases)
# shellcheck source=conf-lib.sh
# shellcheck disable=SC1091
. "$HERE/conf-lib.sh"
slug_case() { # <name> <input> <want>
  if [ "$(conf_slug_of "$2")" = "$3" ]; then
    echo "ok: $1 (pass as expected)"; PASS=$((PASS+1))
  else
    echo "NOT OK: $1 slugify [$2] -> [$(conf_slug_of "$2")] want [$3]"; FAIL_COUNT=$((FAIL_COUNT+1))
  fi
}
slug_case "slug-dots-dashes" "my-py.app" "MY_PY_APP"
slug_case "slug-path-dots-dashes-spaces" "/some/path/a.b-c d" "A_B_C_D"
slug_case "slug-plain" "plain" "PLAIN"
printf '# VERIFY_CMD_X=CHECK=a=b python3 -m py_compile main.py\n' >"$TMP/unit.conf"
if [ "$(conf_value "$TMP/unit.conf" VERIFY_CMD_X)" = "CHECK=a=b python3 -m py_compile main.py" ]; then
  echo "ok: conf-value-first-eq (pass as expected)"; PASS=$((PASS+1))
else
  echo "NOT OK: conf-value-first-eq -> [$(conf_value "$TMP/unit.conf" VERIFY_CMD_X)]"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# 12. unset VERIFY_CMD -> skipped pass line, existing behavior unchanged
if bash "$PREFLIGHT" --dir "$WT1" >"$TMP/unset.out" 2>&1 \
  && grep -qF "no repo verify command configured (skipped" "$TMP/unset.out" \
  && grep -qF "PASS: all checks green" "$TMP/unset.out"; then
  echo "ok: verify-unset-skipped (pass as expected)"; PASS=$((PASS+1))
else
  echo "NOT OK: verify-unset-skipped:"; cat "$TMP/unset.out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# 13. Python fixture repo passes preflight with its own VERIFY_CMD (P1-9):
# fixture brain root (copied preflight + conf-lib + workspace.conf) whose
# VERIFY_CMD_PY_APP runs py_compile in the py-app repo top. The value
# carries a further '=' (CHECK=1) to prove first-'=' parsing end to end.
PYREPO="$TMP/py-app"
git init -q "$PYREPO" 2>/dev/null
git -C "$PYREPO" config user.email "test@example.com"
git -C "$PYREPO" config user.name "test"
printf '[project]\nname = "py-app"\nversion = "0.1.0"\n' >"$PYREPO/pyproject.toml"
printf 'x = 1\n' >"$PYREPO/main.py"
BRAIN="$TMP/brain"
mkdir -p "$BRAIN/scripts"
cp "$PREFLIGHT" "$HERE/conf-lib.sh" "$BRAIN/scripts/"
printf '# VERIFY_CMD_PY_APP=CHECK=1 python3 -m py_compile main.py\n' >"$BRAIN/scripts/workspace.conf"
if bash "$BRAIN/scripts/executor-preflight.sh" --dir "$PYREPO" >"$TMP/py-ok.out" 2>&1 \
  && grep -qF "PASS: repo verify command" "$TMP/py-ok.out" \
  && grep -qF "PASS: all checks green" "$TMP/py-ok.out"; then
  echo "ok: py-verify-pass (pass as expected)"; PASS=$((PASS+1))
else
  echo "NOT OK: py-verify-pass:"; cat "$TMP/py-ok.out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# 14. failing VERIFY_CMD -> FAIL exit 1 naming the check
printf '# VERIFY_CMD_PY_APP=false\n' >"$BRAIN/scripts/workspace.conf"
if bash "$BRAIN/scripts/executor-preflight.sh" --dir "$PYREPO" >"$TMP/py-bad.out" 2>&1; then
  echo "NOT OK: py-verify-fail should FAIL but passed"; FAIL_COUNT=$((FAIL_COUNT+1))
elif grep -qF "FAIL: repo verify command" "$TMP/py-bad.out"; then
  echo "ok: py-verify-fail (failed as expected)"; PASS=$((PASS+1))
else
  echo "NOT OK: py-verify-fail failed without expected message:"; cat "$TMP/py-bad.out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# 15. Linked worktree uses the main repo's slug (unified repo_slug_of):
# wt-other of repo main resolves VERIFY_CMD_MAIN, not VERIFY_CMD_WT_OTHER.
MAINREPO="$TMP/main"
git init -q "$MAINREPO" 2>/dev/null
git -C "$MAINREPO" config user.email "test@example.com"
git -C "$MAINREPO" config user.name "test"
printf 'x = 1\n' >"$MAINREPO/main.py"
git -C "$MAINREPO" add -A
git -C "$MAINREPO" commit -qm "base"
WTOTHER="$TMP/wt-other"
git -C "$MAINREPO" worktree add -q "$WTOTHER" HEAD
if [ "$(repo_slug_of "$WTOTHER")" = "main" ] && [ "$(repo_slug_of "$MAINREPO")" = "main" ] && [ "$(repo_slug_of "$NOTWT")" = "notwt" ]; then
  echo "ok: repo-slug-worktree (pass as expected)"; PASS=$((PASS+1))
else
  echo "NOT OK: repo-slug-worktree -> wt-other=[$(repo_slug_of "$WTOTHER")] main=[$(repo_slug_of "$MAINREPO")] notwt=[$(repo_slug_of "$NOTWT")]"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
printf '# VERIFY_CMD_MAIN=CHECK=1 true\n' >"$BRAIN/scripts/workspace.conf"
if bash "$BRAIN/scripts/executor-preflight.sh" --dir "$WTOTHER" >"$TMP/wt-ok.out" 2>&1 \
  && grep -qF "PASS: repo verify command" "$TMP/wt-ok.out" \
  && grep -qF "PASS: all checks green" "$TMP/wt-ok.out"; then
  echo "ok: verify-worktree-slug (pass as expected)"; PASS=$((PASS+1))
else
  echo "NOT OK: verify-worktree-slug:"; cat "$TMP/wt-ok.out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
