#!/usr/bin/env bash
# Offline tests for scripts/check-skills-drift.sh. Tmp fixture roots only, no network.
# Run: bash scripts/check-skills-drift.test.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$HERE/check-skills-drift.sh"
REPO="$(cd "$HERE/.." && pwd)"

TMP="$(mktemp -d /tmp/check-skills-drift-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0

# Clean fixture root: alpha (non-local, MIT) + beta (local, unverified license).
# Manifest is generated so only the per-test mutation can drift.
make_root() { # <name>
  local root="$TMP/$1"
  mkdir -p "$root/.agents/skills/alpha" "$root/.agents/skills/beta"
  printf '# alpha\n' >"$root/.agents/skills/alpha/SKILL.md"
  printf '# beta\n' >"$root/.agents/skills/beta/SKILL.md"
  write_sources "$root"
  bash "$CHECK" --root "$root" --write-manifest >/dev/null
  printf '%s' "$root"
}

write_sources() { # <root>
  cat >"$1/.agents/SKILL_SOURCES.md" <<'EOF'
# SKILL_SOURCES.md - fixture

| Skill | Local path | Upstream URL | Upstream path | Pulled commit | License (verified) | Adaptation |
|---|---|---|---|---|---|---|
| alpha | `.agents/skills/alpha` | https://example.com/upstream | `skills/alpha/` | `abc123` | MIT | Vendored |
| beta | `.agents/skills/beta` | local | `—` | `—` | unverified (repo LICENSE governs) | Local-origin |
EOF
}

# expect <name> <root> <want-rc> [output pattern]
expect() {
  local name="$1" root="$2" want="$3" pat="${4:-}" rc=0
  bash "$CHECK" --root "$root" >"$TMP/$name.out" 2>&1 || rc=$?
  cat "$TMP/$name.out" >"$TMP/$name.all" 2>/dev/null || true
  if [ "$rc" -ne "$want" ]; then
    echo "NOT OK: $name want exit $want, got $rc:"; cat "$TMP/$name.out"; FAIL_COUNT=$((FAIL_COUNT + 1)); return
  fi
  if [ -n "$pat" ] && ! grep -qF -- "$pat" "$TMP/$name.out"; then
    echo "NOT OK: $name exit $rc but output misses: $pat"; cat "$TMP/$name.out"; FAIL_COUNT=$((FAIL_COUNT + 1)); return
  fi
  echo "ok: $name (exit $rc)"; PASS=$((PASS + 1))
}

# 1. Clean fixture passes.
R="$(make_root clean)"; expect "clean-pass" "$R" 0 "PASS"

# 2. Parity: skill dir without a row fails, naming the skill.
R="$(make_root dir-no-row)"; mkdir -p "$R/.agents/skills/gamma"; printf '# gamma\n' >"$R/.agents/skills/gamma/SKILL.md"
bash "$CHECK" --root "$R" --write-manifest >/dev/null
expect "dir-without-row" "$R" 1 "gamma"

# 3. Parity: row without a skill dir fails, naming the skill.
R="$(make_root row-no-dir)"
# shellcheck disable=SC2016 # literal backticks are the markdown cell syntax
printf '%s\n' '| delta | `.agents/skills/delta` | https://example.com/delta | `skills/delta/` | `def456` | MIT | Vendored |' >>"$R/.agents/SKILL_SOURCES.md"
expect "row-without-dir" "$R" 1 "delta"

# 4. Manifest mismatch: SKILL.md edited after the manifest fails, naming the skill.
R="$(make_root hash-mismatch)"; printf '# alpha edited\n' >>"$R/.agents/skills/alpha/SKILL.md"
expect "manifest-mismatch" "$R" 1 "alpha"

# 5. Missing manifest fails.
R="$(make_root missing-manifest)"; rm -f "$R/.agents/skills/MANIFEST.sha256"
expect "missing-manifest" "$R" 1 "missing manifest"

# 6. Orphan file directly under .agents/skills/ fails, naming it.
R="$(make_root orphan)"; printf 'MIT\n' >"$R/.agents/skills/productivity-LICENSE"
expect "orphan-file" "$R" 1 "orphan file"

# 6b. Orphan dir (productize review fix9): immediate child directory
#     without SKILL.md fails, naming it - visible and hidden alike.
R="$(make_root orphan-dir)"; mkdir -p "$R/.agents/skills/zeta-orphan"; printf 'note\n' >"$R/.agents/skills/zeta-orphan/note.txt"
expect "orphan-dir" "$R" 1 "zeta-orphan"
R="$(make_root orphan-hidden)"
# shellcheck disable=SC1012 # literal leading dot is the hidden-dir fixture
mkdir -p "$R/.agents/skills/.hidden-orphan"; printf 'note\n' >"$R/.agents/skills/.hidden-orphan/note.txt"
expect "orphan-hidden-dir" "$R" 1 ".hidden-orphan"

# 7. --write-manifest roundtrip: edit, rewrite (prints count), check passes.
R="$(make_root write-roundtrip)"; printf '# alpha v2\n' >>"$R/.agents/skills/alpha/SKILL.md"
rc=0; out="$(bash "$CHECK" --root "$R" --write-manifest 2>&1)" || rc=$?
counts="$(wc -l <"$R/.agents/skills/MANIFEST.sha256" | tr -d ' ')"
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -qF "2 entries" && [ "$counts" = "2" ]; then
  echo "ok: write-manifest-roundtrip (exit 0, count printed + 2 lines)"; PASS=$((PASS + 1))
else
  echo "NOT OK: write-manifest-roundtrip rc=$rc lines=$counts out=$out"; FAIL_COUNT=$((FAIL_COUNT + 1))
fi
expect "write-roundtrip-then-pass" "$R" 0 "PASS"

# 8. Incomplete row: empty license cell fails.
R="$(make_root empty-license)"
sed -i 's/| MIT |/|  |/' "$R/.agents/SKILL_SOURCES.md"
expect "empty-license" "$R" 1 "empty License"

# 9. Unverified license passes completeness but warns (beta is already unverified).
R="$(make_root unverified-license)"
sed -i 's/| MIT |/| unverified |/' "$R/.agents/SKILL_SOURCES.md"
expect "unverified-license-warn" "$R" 0 "WARN"

# 10. Env override roots the check without --root.
R="$(make_root env-root)"
rc=0; CHECK_SKILLS_DRIFT_ROOT="$R" bash "$CHECK" >"$TMP/env.out" 2>&1 || rc=$?
if [ "$rc" -eq 0 ] && grep -qF "PASS" "$TMP/env.out"; then
  echo "ok: env-root-override (exit 0)"; PASS=$((PASS + 1))
else
  echo "NOT OK: env-root-override rc=$rc:"; cat "$TMP/env.out"; FAIL_COUNT=$((FAIL_COUNT + 1))
fi

# 11. Usage/io fail-closed: unknown arg and missing root exit 2.
rc=0; bash "$CHECK" --bogus >/dev/null 2>"$TMP/bogus.err" || rc=$?
if [ "$rc" -eq 2 ]; then echo "ok: unknown-arg (exit 2)"; PASS=$((PASS + 1));
else echo "NOT OK: unknown-arg want exit 2, got $rc:"; cat "$TMP/bogus.err"; FAIL_COUNT=$((FAIL_COUNT + 1)); fi

rc=0; bash "$CHECK" --root "$TMP/no-such-dir" >/dev/null 2>"$TMP/noroot.err" || rc=$?
if [ "$rc" -eq 2 ]; then echo "ok: missing-root (exit 2)"; PASS=$((PASS + 1));
else echo "NOT OK: missing-root want exit 2, got $rc:"; cat "$TMP/noroot.err"; FAIL_COUNT=$((FAIL_COUNT + 1)); fi

# 12. Local-row detection is exact-match: a 'https://localhost/fake' URL
# with '—' upstream path + pulled commit + a real license fails completeness.
R="$(make_root localhost-row)"
# shellcheck disable=SC2016 # literal backticks are the markdown cell syntax
sed -i 's|https://example.com/upstream|https://localhost/fake|; s|`skills/alpha/`|`—`|; s|`abc123`|`—`|' "$R/.agents/SKILL_SOURCES.md"
expect "localhost-not-local" "$R" 1 "alpha"

# 13. Real repo root passes.
rc=0; bash "$CHECK" --root "$REPO" >"$TMP/real.out" 2>&1 || rc=$?
if [ "$rc" -eq 0 ] && grep -qF "PASS" "$TMP/real.out"; then
  echo "ok: real-repo-passes (exit 0)"; PASS=$((PASS + 1))
else
  echo "NOT OK: real repo should PASS, rc=$rc:"; cat "$TMP/real.out"; FAIL_COUNT=$((FAIL_COUNT + 1))
fi

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
