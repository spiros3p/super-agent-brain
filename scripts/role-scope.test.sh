#!/usr/bin/env bash
# Offline tests for scripts/role-scope.sh (path-scope gate library).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
. "$HERE/role-scope.sh"

TMP="$(mktemp -d /tmp/role-scope-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { PASS=$((PASS+1)); echo "ok: $1"; }
bad() { FAIL_COUNT=$((FAIL_COUNT+1)); echo "NOT OK: $1"; }
assert_eq() { # <name> <got> <want>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi
}

cat >"$TMP/scope.json" <<'EOF'
{
  "designer": ["design/**", "assets/**"],
  "tester": ["tests/**", "scripts/tests/**", "scripts/*.test.sh", "scripts/test-*.sh", "playwright.config.*"],
  "build_forbidden": ["tests/**", "e2e/**", "playwright.config.*"]
}
EOF
cat >"$TMP/scope-empty-build.json" <<'EOF'
{"designer": ["design/**"], "tester": ["tests/**"], "build_forbidden": []}
EOF
printf 'not json\n' >"$TMP/bad-json.json"
printf '{"designer": "design/**"}\n' >"$TMP/bad-type.json"
printf '{"designer": [""]}\n' >"$TMP/bad-empty-pattern.json"
printf '{"unrelated": []}\n' >"$TMP/bad-no-roles.json"

# config validation
role_scope_config_ok "$TMP/scope.json" && ok "config valid" || bad "config valid"
role_scope_config_ok "$TMP/scope-empty-build.json" && ok "config valid (empty build_forbidden)" || bad "config valid empty"
if role_scope_config_ok "$TMP/missing.json"; then bad "missing config must fail"; else ok "missing config fails"; fi
for f in bad-json bad-type bad-empty-pattern bad-no-roles; do
  if role_scope_config_ok "$TMP/$f.json"; then bad "$f must fail"; else ok "$f fails"; fi
done

# glob matching
role_path_allowed "$TMP/scope.json" designer "design/blueprint.md" && ok "design/** matches file" || bad "design/** matches file"
role_path_allowed "$TMP/scope.json" designer "design/sub/dir/tokens.json" && ok "design/** matches nested" || bad "design/** matches nested"
if role_path_allowed "$TMP/scope.json" designer "designx/file"; then bad "design/** must not match designx"; else ok "design/** rejects sibling prefix"; fi
if role_path_allowed "$TMP/scope.json" designer "src/App.astro"; then bad "designer rejects source"; else ok "designer rejects source"; fi
role_path_allowed "$TMP/scope.json" tester "tests/e2e/checkout.spec.ts" && ok "tester tests/** matches" || bad "tester tests/** matches"
role_path_allowed "$TMP/scope.json" tester "scripts/role-scope.test.sh" && ok "tester single-star matches" || bad "tester single-star matches"
if role_path_allowed "$TMP/scope.json" tester "scripts/sub/role-scope.test.sh"; then bad "single-star must not cross slash"; else ok "single-star does not cross slash"; fi
role_path_allowed "$TMP/scope.json" tester "playwright.config.ts" && ok "playwright.config.* matches" || bad "playwright.config.* matches"
if role_path_allowed "$TMP/scope.json" tester "src/lib.test.ts"; then bad "tester rejects source"; else ok "tester rejects source"; fi

# offenders: designer
out="$(printf 'design/a.md\nsrc/main.ts\n' | role_scope_offenders "$TMP/scope.json" designer tickx "$TMP/verdicts-none.tsv")"
assert_eq "designer offenders" "$out" "src/main.ts"
# missing config fails closed: all paths + marker
out="$(printf 'design/a.md\n' | role_scope_offenders "$TMP/missing.json" designer tickx "$TMP/verdicts-none.tsv")"
case "$out" in *"missing-or-invalid-.opencode-scope.json"*) ok "designer missing config marker" ;; *) bad "designer missing config marker: $out" ;; esac
case "$out" in *"design/a.md"*) ok "designer missing config prints paths" ;; *) bad "designer missing config prints paths" ;; esac
# tester invalid config fails closed
out="$(printf 'tests/x.ts\n' | role_scope_offenders "$TMP/bad-json.json" tester tickx "$TMP/verdicts-none.tsv")"
case "$out" in *"missing-or-invalid-.opencode-scope.json"*) ok "tester invalid config marker" ;; *) bad "tester invalid config marker: $out" ;; esac
# tester clean
out="$(printf 'tests/x.ts\nsrc/app.ts\n' | role_scope_offenders "$TMP/scope.json" tester tickx "$TMP/verdicts-none.tsv")"
assert_eq "tester offenders" "$out" "src/app.ts"
# unknown role fails closed
out="$(printf 'anything\n' | role_scope_offenders "$TMP/scope.json" architect tickx "$TMP/verdicts-none.tsv")"
assert_eq "unknown role fails closed" "$out" "anything"

# build gate + verdict ledger
printf 'ts_epoch\tticket\tverdict\taudit_ref\tnote\n' >"$TMP/verdicts.tsv"
printf '1\ttick-other\tbuild\t-\tno\n' >>"$TMP/verdicts.tsv"
printf '2\ttick-wrongverdict\tother\tref-1\tno\n' >>"$TMP/verdicts.tsv"
printf '3\ttick-noaudit\ttest-bug\t-\tno\n' >>"$TMP/verdicts.tsv"
out="$(printf 'tests/x.ts\nsrc/app.ts\n' | role_scope_offenders "$TMP/scope.json" build tickx "$TMP/verdicts.tsv")"
assert_eq "build forbidden offenders" "$out" "tests/x.ts"
for t in tick-other tick-wrongverdict tick-noaudit; do
  out="$(printf 'tests/x.ts\n' | role_scope_offenders "$TMP/scope.json" build "$t" "$TMP/verdicts.tsv")"
  assert_eq "build forbidden needs test-bug+audit ($t)" "$out" "tests/x.ts"
done
out="$(printf 'tests/x.ts\n' | role_scope_offenders "$TMP/scope.json" build tick-noaudit "$TMP/verdicts.tsv")"
# add valid confirmed verdict and re-check
printf '4\ttick-confirmed\ttest-bug\taudit-2026-12-01\tconfirmed\n' >>"$TMP/verdicts.tsv"
out="$(printf 'tests/x.ts\nsrc/app.ts\n' | role_scope_offenders "$TMP/scope.json" build tick-confirmed "$TMP/verdicts.tsv")"
assert_eq "build cleared by confirmed verdict" "$out" ""
# unconfirmed verdict must not clear
out="$(printf 'tests/x.ts\n' | role_scope_offenders "$TMP/scope.json" build tick-other "$TMP/verdicts.tsv")"
assert_eq "build not cleared by other ticket verdict" "$out" "tests/x.ts"
# empty build_forbidden leaves build unrestricted
out="$(printf 'tests/x.ts\n' | role_scope_offenders "$TMP/scope-empty-build.json" build tickx "$TMP/verdicts.tsv")"
assert_eq "build unrestricted with empty build_forbidden" "$out" ""

# role names
for r in build designer tester; do role_name_ok "$r" && ok "role $r ok" || bad "role $r ok"; done
for r in architect "" reviewer; do if role_name_ok "$r"; then bad "role '$r' must fail"; else ok "role '$r' rejected"; fi; done

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
