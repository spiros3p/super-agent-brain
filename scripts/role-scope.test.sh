#!/usr/bin/env bash
# Offline tests for scripts/role-scope.sh (path-scope gate library).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
. "$HERE/role-scope.sh"
export ROLE_SCOPE_ALLOW_TESTS=1

TMP="$(mktemp -d /tmp/role-scope-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { PASS=$((PASS+1)); echo "ok: $1"; }
bad() { FAIL_COUNT=$((FAIL_COUNT+1)); echo "NOT OK: $1"; }
assert_eq() { # <name> <got> <want>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi
}
offenders_for() { # <config> <role> <path>: live-matcher offenders (empty = allowed)
  printf '%s\n' "$3" | role_scope_offenders "$1" "$2" tickx "$TMP/verdicts-none.tsv"
}

cat >"$TMP/scope.json" <<'EOF'
{
  "designer": ["design/**"],
  "tester": ["tests/**", "scripts/tests/**", "scripts/*.test.sh", "scripts/test-*.sh", "playwright.config.*"],
  "build_forbidden": ["tests/**", "e2e/**", "playwright.config.*"]
}
EOF
cat >"$TMP/scope-empty-build.json" <<'EOF'
{"designer": ["design/**"], "tester": ["tests/**"], "build_forbidden": [], "platform": true}
EOF
cat >"$TMP/scope-empty-noplatform.json" <<'EOF'
{"designer": ["design/**"], "tester": ["tests/**"], "build_forbidden": []}
EOF
cat >"$TMP/scope-glob-q.json" <<'EOF'
{"designer": ["design/**"], "tester": ["tests/?.spec.ts"], "build_forbidden": ["tests/**"]}
EOF
cat >"$TMP/scope-glob-star.json" <<'EOF'
{"designer": ["design/**"], "tester": ["scripts/*.test.sh"], "build_forbidden": ["tests/**"]}
EOF
cat >"$TMP/scope-glob-double.json" <<'EOF'
{"designer": ["design/**"], "tester": ["a/**/b"], "build_forbidden": ["tests/**"]}
EOF
cat >"$TMP/scope-glob-doubleslash.json" <<'EOF'
{"designer": ["design/**"], "tester": ["tests/**/*.ts"], "build_forbidden": ["tests/**"]}
EOF
# dispatch log for audit_ref verification (audits row ts 1700000100 / ticket tick-confirmed)
printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n' >"$TMP/dispatch-log.tsv"
printf '1700000100\t2026-12-01T00:00:00Z\taudits\tplan\topencode-go/muse-ember-1.1\thigh\ttick-confirmed\tresearch\t\n' >>"$TMP/dispatch-log.tsv"
printf '1700000101\t2026-12-01T00:00:01Z\taudits\tplan\topencode-go/muse-ember-1.1\thigh\ttick-forged\tresearch\t\n' >>"$TMP/dispatch-log.tsv"
printf 'not json\n' >"$TMP/bad-json.json"
printf '{"designer": "design/**"}\n' >"$TMP/bad-type.json"
printf '{"designer": [""]}\n' >"$TMP/bad-empty-pattern.json"
printf '{"unrelated": []}\n' >"$TMP/bad-no-roles.json"

# config validation
role_scope_config_ok "$TMP/scope.json" && ok "config valid" || bad "config valid"
role_scope_config_ok "$TMP/scope-empty-build.json" && ok "config valid (platform empty build_forbidden)" || bad "config valid empty"
if role_scope_config_ok "$TMP/scope-empty-noplatform.json"; then bad "empty build_forbidden without platform must fail"; else ok "empty build_forbidden without platform fails"; fi
if role_scope_config_ok "$TMP/missing.json"; then bad "missing config must fail"; else ok "missing config fails"; fi
for f in bad-json bad-type bad-empty-pattern bad-no-roles; do
  if role_scope_config_ok "$TMP/$f.json"; then bad "$f must fail"; else ok "$f fails"; fi
done

# glob matching (through live role_scope_offenders; empty offenders = allowed)
assert_eq "design/** matches file" "$(offenders_for "$TMP/scope.json" designer "design/blueprint.md")" ""
assert_eq "design/** matches nested" "$(offenders_for "$TMP/scope.json" designer "design/sub/dir/tokens.json")" ""
assert_eq "design/** rejects sibling prefix" "$(offenders_for "$TMP/scope.json" designer "designx/file.md")" "designx/file.md"
assert_eq "designer rejects source" "$(offenders_for "$TMP/scope.json" designer "src/App.astro")" "src/App.astro"
assert_eq "tester tests/** matches" "$(offenders_for "$TMP/scope.json" tester "tests/e2e/checkout.spec.ts")" ""
assert_eq "tester single-star matches" "$(offenders_for "$TMP/scope.json" tester "scripts/role-scope.test.sh")" ""
assert_eq "single-star does not cross slash" "$(offenders_for "$TMP/scope.json" tester "scripts/sub/role-scope.test.sh")" "scripts/sub/role-scope.test.sh"
assert_eq "playwright.config.* matches" "$(offenders_for "$TMP/scope.json" tester "playwright.config.ts")" ""
assert_eq "tester rejects source" "$(offenders_for "$TMP/scope.json" tester "src/lib.test.ts")" "src/lib.test.ts"
assert_eq "? matches one char" "$(offenders_for "$TMP/scope-glob-q.json" tester "tests/a.spec.ts")" ""
assert_eq "? rejects two chars" "$(offenders_for "$TMP/scope-glob-q.json" tester "tests/ab.spec.ts")" "tests/ab.spec.ts"
assert_eq "single-star matches (per-pattern)" "$(offenders_for "$TMP/scope-glob-star.json" tester "scripts/role-scope.test.sh")" ""
assert_eq "single-star does not cross slash (per-pattern)" "$(offenders_for "$TMP/scope-glob-star.json" tester "scripts/sub/role-scope.test.sh")" "scripts/sub/role-scope.test.sh"
assert_eq "** matches nested" "$(offenders_for "$TMP/scope-glob-double.json" tester "a/x/y/b")" ""
assert_eq "** matches single segment" "$(offenders_for "$TMP/scope-glob-double.json" tester "a/x/b")" ""
assert_eq "**/ matches zero dirs" "$(offenders_for "$TMP/scope-glob-doubleslash.json" tester "tests/x.ts")" ""
assert_eq "**/ matches nested dirs" "$(offenders_for "$TMP/scope-glob-doubleslash.json" tester "tests/a/b.ts")" ""

# offenders: designer
out="$(printf 'design/a.md\nsrc/main.ts\n' | role_scope_offenders "$TMP/scope.json" designer tickx "$TMP/verdicts-none.tsv")"
assert_eq "designer offenders" "$out" "src/main.ts"
out="$(printf 'design/x.html\ndesign/x.tsx\nassets/logo.png\ndesign/icon.svg\ndesign/noext\ndesign/ok.md\n' | role_scope_offenders "$TMP/scope.json" designer tickx "$TMP/verdicts-none.tsv")"
assert_eq "designer denies code extensions and assets/" "$out" "design/x.html
design/x.tsx
assets/logo.png
design/icon.svg
design/noext"
# config file itself is always forbidden (cannot weaken own gate)
out="$(printf '.opencode-scope.json\n' | role_scope_offenders "$TMP/scope.json" build tickx "$TMP/verdicts.tsv")"
assert_eq "config path always forbidden" "$out" ".opencode-scope.json"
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
printf 'ts_epoch\tticket\tverdict\taudit_ref\tpath\tnote\n' >"$TMP/verdicts.tsv"
printf '1\ttick-other\tbuild\t-\t-\tno\n' >>"$TMP/verdicts.tsv"
printf '2\ttick-wrongverdict\tother\tref-1\t-\tno\n' >>"$TMP/verdicts.tsv"
printf '3\ttick-noaudit\ttest-bug\t1700000100\ttests/**\tno\n' >>"$TMP/verdicts.tsv"
out="$(printf 'tests/x.ts\nsrc/app.ts\n' | role_scope_offenders "$TMP/scope.json" build tickx "$TMP/verdicts.tsv")"
assert_eq "build forbidden offenders" "$out" "tests/x.ts"
for t in tick-other tick-wrongverdict tick-noaudit; do
  out="$(printf 'tests/x.ts\n' | role_scope_offenders "$TMP/scope.json" build "$t" "$TMP/verdicts.tsv")"
  assert_eq "build forbidden needs test-bug+audit ($t)" "$out" "tests/x.ts"
done
out="$(printf 'tests/x.ts\n' | role_scope_offenders "$TMP/scope.json" build tick-noaudit "$TMP/verdicts.tsv")"
# add valid confirmed verdict and re-check
printf '4\ttick-confirmed\ttest-bug\t1700000100\ttests/**\tconfirmed\n' >>"$TMP/verdicts.tsv"
out="$(printf 'tests/x.ts\nsrc/app.ts\n' | role_scope_offenders "$TMP/scope.json" build tick-confirmed "$TMP/verdicts.tsv")"
assert_eq "build cleared by confirmed verdict" "$out" ""
# unconfirmed verdict must not clear
out="$(printf 'tests/x.ts\n' | role_scope_offenders "$TMP/scope.json" build tick-other "$TMP/verdicts.tsv")"
assert_eq "build not cleared by other ticket verdict" "$out" "tests/x.ts"
# forged audit_ref (no matching audits dispatch row) must not clear
printf '5\ttick-confirmed\ttest-bug\t9999999999\te2e/**\tforged\n' >>"$TMP/verdicts.tsv"
out="$(printf 'e2e/x.ts\n' | role_scope_offenders "$TMP/scope.json" build tick-confirmed "$TMP/verdicts.tsv")"
assert_eq "forged verdict does not clear" "$out" "e2e/x.ts"
# missing verdict note must not clear
printf '6\ttick-confirmed\ttest-bug\t1700000100\te2e/**\t\n' >>"$TMP/verdicts.tsv"
out="$(printf 'e2e/x.ts\n' | role_scope_offenders "$TMP/scope.json" build tick-confirmed "$TMP/verdicts.tsv")"
assert_eq "verdict without note does not clear" "$out" "e2e/x.ts"
# -z rename old-path parser (quoted non-ASCII name -> raw old path)
out="$(printf 'R100\0tests/\303\251.spec.ts\0src/x.ts\0M\0src/a.ts\0' | old_paths_from_name_status_z)"
assert_eq "rename -z old path unquoted" "$out" "tests/é.spec.ts"
# empty build_forbidden leaves build unrestricted
out="$(printf 'tests/x.ts\n' | role_scope_offenders "$TMP/scope-empty-build.json" build tickx "$TMP/verdicts.tsv")"
assert_eq "build unrestricted with platform empty build_forbidden" "$out" ""
# missing/invalid config fails closed for build too (no silent unrestricted)
out="$(printf 'tests/x.ts\n' | role_scope_offenders "$TMP/missing.json" build tickx "$TMP/verdicts.tsv")"
case "$out" in *"tests/x.ts"*"missing-or-invalid-.opencode-scope.json"*) ok "build missing config fails closed" ;; *) bad "build missing config fails closed: $out" ;; esac
out="$(printf 'tests/x.ts\n' | role_scope_offenders "$TMP/scope-empty-noplatform.json" build tickx "$TMP/verdicts.tsv")"
case "$out" in *"missing-or-invalid-.opencode-scope.json"*) ok "build non-platform empty config fails closed" ;; *) bad "build non-platform empty config fails closed: $out" ;; esac

# record-verdict.sh: single writer, audit_ref must match audits dispatch row
mkdir -p "$TMP/state-rv"
cp "$TMP/dispatch-log.tsv" "$TMP/state-rv/dispatch-log.tsv"
if OPENCODE_EXEC_STATE="$TMP/state-rv" bash "$HERE/record-verdict.sh" --ticket tick-confirmed --audit-ref 9999999999 --path 'tests/**' --note forged 2>/dev/null; then bad "record-verdict forged ref refused"; else ok "record-verdict forged ref refused"; fi
if OPENCODE_EXEC_STATE="$TMP/state-rv" bash "$HERE/record-verdict.sh" --ticket tick-confirmed --audit-ref 1700000100 --path 'tests/**' --note confirmed 2>/dev/null; then ok "record-verdict valid recorded"; else bad "record-verdict valid recorded"; fi
assert_eq "record-verdict row written" "$(awk -F'\t' 'NR==2{print $2" "$3" "$4" "$5}' "$TMP/state-rv/verdicts.tsv")" "tick-confirmed test-bug 1700000100 tests/**"
out="$(printf 'tests/x.ts\n' | role_scope_offenders "$TMP/scope.json" build tick-confirmed "$TMP/state-rv/verdicts.tsv")"
assert_eq "recorded verdict clears scoped path" "$out" ""
out="$(printf 'e2e/x.ts\n' | role_scope_offenders "$TMP/scope.json" build tick-confirmed "$TMP/state-rv/verdicts.tsv")"
assert_eq "recorded verdict does not clear other path" "$out" "e2e/x.ts"
# B-1: default (env unset) writer resolves to <platform>/.opencode-exec like readers
mkdir -p "$TMP/platform/scripts" "$TMP/platform/.opencode-exec"
cp "$HERE/record-verdict.sh" "$HERE/ledger-lib.sh" "$HERE/role-scope.sh" "$TMP/platform/scripts/"
cp "$TMP/dispatch-log.tsv" "$TMP/platform/.opencode-exec/dispatch-log.tsv"
if (unset OPENCODE_EXEC_STATE; bash "$TMP/platform/scripts/record-verdict.sh" --ticket tick-confirmed --audit-ref 1700000100 --path 'tests/**' --note confirmed >/dev/null 2>&1) && [ -f "$TMP/platform/.opencode-exec/verdicts.tsv" ]; then ok "record-verdict default state dir"; else bad "record-verdict default state dir"; fi
# S3 parity: OPENCODE_EXEC_STATE without ROLE_SCOPE_ALLOW_TESTS=1 is
# IGNORED (role_state_dir canonical helper) — verdict lands in the
# default platform state dir, not the env dir.
if (unset ROLE_SCOPE_ALLOW_TESTS; OPENCODE_EXEC_STATE="$TMP/state-rv" bash "$TMP/platform/scripts/record-verdict.sh" --ticket tick-confirmed --audit-ref 1700000100 --path 'tests/envignored/**' --note envignored >/dev/null 2>&1) \
    && grep -qF "envignored" "$TMP/platform/.opencode-exec/verdicts.tsv" \
    && ! grep -qF "envignored" "$TMP/state-rv/verdicts.tsv" 2>/dev/null; then ok "record-verdict env ignored without allow-tests flag"; else bad "record-verdict env ignored without allow-tests flag"; fi
if (unset OPENCODE_EXEC_STATE; bash "$TMP/platform/scripts/record-verdict.sh" --ticket tick-confirmed --audit-ref 1700000100 --path '**' --note x >/dev/null 2>&1); then bad "record-verdict over-broad glob refused"; else ok "record-verdict over-broad glob refused"; fi
if OPENCODE_EXEC_STATE="$TMP/state-rv" bash "$HERE/record-verdict.sh" --ticket tick-confirmed --audit-ref 1700000100 --path 'playwright.config.*' --note rootglob 2>/dev/null; then ok "record-verdict root glob allowed"; else bad "record-verdict root glob allowed"; fi
for _broad in '**/*.ts' '*/**' '**/*.*' 't?sts/**' '*.*' '?*'; do
  if OPENCODE_EXEC_STATE="$TMP/state-rv" bash "$HERE/record-verdict.sh" --ticket tick-confirmed --audit-ref 1700000100 --path "$_broad" --note x >/dev/null 2>&1; then bad "record-verdict broad glob refused ($_broad)"; else ok "record-verdict broad glob refused ($_broad)"; fi
done
# concurrent fresh-ledger writes serialize: one header, every row appended.
CONC="$TMP/state-conc"; mkdir -p "$CONC"
cp "$TMP/dispatch-log.tsv" "$CONC/dispatch-log.tsv"
conc_pids=()
for i in 1 2 3 4 5 6 7 8; do
  OPENCODE_EXEC_STATE="$CONC" bash "$HERE/record-verdict.sh" --ticket tick-confirmed --audit-ref 1700000100 --path "tests/c$i/**" --note "c$i" >/dev/null 2>&1 &
  conc_pids+=("$!")
done
conc_rc=0
for p in "${conc_pids[@]}"; do wait "$p" || conc_rc=1; done
assert_eq "concurrent record-verdict all succeed" "$conc_rc" "0"
assert_eq "concurrent ledger one header" "$(grep -c '^ts_epoch' "$CONC/verdicts.tsv")" "1"
assert_eq "concurrent ledger all rows" "$(awk 'NR>1{n++} END{print n+0}' "$CONC/verdicts.tsv")" "8"
if [ -f "$CONC/verdicts.lock" ] && awk -F'	' 'NR>1 && NF!=6 {bad=1} END{exit bad}' "$CONC/verdicts.tsv"; then
  ok "concurrent ledger lock + valid rows"
else
  bad "concurrent ledger lock + valid rows"
fi

# rotated-only audit row (B8): audits row only in dispatch-log.tsv.1.gz
# still confirms verdicts (python matcher) and record-verdict audit-ref.
mkdir -p "$TMP/state-rot"
printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n' >"$TMP/state-rot/dispatch-log.tsv"
{
  printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n'
  printf '1700000200\t2026-12-01T00:00:00Z\taudits\tplan\topencode-go/muse-ember-1.1\thigh\ttick-rot\tresearch\t\n'
} | gzip >"$TMP/state-rot/dispatch-log.tsv.1.gz"
printf 'ts_epoch\tticket\tverdict\taudit_ref\tpath\tnote\n' >"$TMP/state-rot/verdicts.tsv"
printf '7\ttick-rot\ttest-bug\t1700000200\ttests/**\trotated-only\n' >>"$TMP/state-rot/verdicts.tsv"
out="$(printf 'tests/x.ts\n' | role_scope_offenders "$TMP/scope.json" build tick-rot "$TMP/state-rot/verdicts.tsv")"
assert_eq "rotated-only audit row clears verdict path" "$out" ""
if OPENCODE_EXEC_STATE="$TMP/state-rot" bash "$HERE/record-verdict.sh" --ticket tick-rot --audit-ref 1700000200 --path 'e2e/**' --note rotated-only >/dev/null 2>&1; then ok "record-verdict rotated-only audit-ref"; else bad "record-verdict rotated-only audit-ref"; fi

# single-pass matcher: a 400-path check starts python3 exactly once (PATH shim)
REAL_PY="$(command -v python3 || true)"
if [ -n "$REAL_PY" ]; then
  mkdir -p "$TMP/shimbin"
  {
    printf '#!/bin/sh\n'
    printf 'printf "x\\n" >>"%s/py-count"\n' "$TMP"
    printf 'exec "%s" "$@"\n' "$REAL_PY"
  } >"$TMP/shimbin/python3"
  chmod +x "$TMP/shimbin/python3"
  { for i in $(seq 1 300); do printf 'tests/a/%s.ts\n' "$i"; done; for i in $(seq 1 100); do printf 'src/b/%s.ts\n' "$i"; done; } >"$TMP/many-paths.txt"
  rm -f "$TMP/py-count"
  out="$(PATH="$TMP/shimbin:$PATH" bash -c '. "$1/scripts/role-scope.sh"; role_scope_offenders "$2" tester tickx "$3" <"$4"' _ "$HERE/.." "$TMP/scope.json" "$TMP/verdicts-none.tsv" "$TMP/many-paths.txt")"
  assert_eq "single python3 start for 400-path check" "$(grep -c . "$TMP/py-count" || true)" "1"
  assert_eq "400-path check offenders" "$(printf '%s\n' "$out" | grep -c . || true)" "100"
else
  bad "single python3 start (no real python3 to shim)"
fi

# role names
for r in build designer tester; do role_name_ok "$r" && ok "role $r ok" || bad "role $r ok"; done
for r in architect "" reviewer; do if role_name_ok "$r"; then bad "role '$r' must fail"; else ok "role '$r' rejected"; fi; done

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
