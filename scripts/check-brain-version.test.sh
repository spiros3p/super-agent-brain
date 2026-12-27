#!/usr/bin/env bash
# Tests for scripts/check-brain-version.sh. No network.
# Run: bash scripts/check-brain-version.test.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$HERE/check-brain-version.sh"
REPO="$(cd "$HERE/.." && pwd)"

TMP="$(mktemp -d /tmp/check-brain-version-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
expect_rc() { # <name> <want-rc> <version-text|MISSING> <changelog-text|MISSING>
  local name="$1" want="$2" vtext="$3" ctext="$4" rc=0
  local vfile="$TMP/$name.VERSION" cfile="$TMP/$name.CHANGELOG.md"
  rm -f "$vfile" "$cfile"
  [ "$vtext" != "MISSING" ] && printf '%s\n' "$vtext" >"$vfile"
  [ "$ctext" != "MISSING" ] && printf '%s\n' "$ctext" >"$cfile"
  bash "$CHECK" --version-file "$vfile" --changelog "$cfile" >/dev/null 2>"$TMP/$name.err" || rc=$?
  if [ "$rc" -eq "$want" ]; then
    echo "ok: $name (exit $rc as expected)"; PASS=$((PASS+1))
  else
    echo "NOT OK: $name want exit $want, got $rc:"; cat "$TMP/$name.err"; FAIL_COUNT=$((FAIL_COUNT+1))
  fi
}

UNREL='# Changelog
## [Unreleased]
### Added
- x'
REL_MATCH='# Changelog
## [Unreleased]
## [0.1.0] - 2026-12-27'
REL_MATCH_FIRST='# Changelog
## [0.1.0] - 2026-12-27
### Added
- x'
REL_MISMATCH='# Changelog
## [0.2.0] - 2026-12-27'
NO_HEADING='# Changelog
nothing here'

# 1. Unreleased-only top passes
expect_rc "unreleased-pass" 0 "0.1.0" "$UNREL"
# 2. Released heading == VERSION passes (Unreleased above a matching release section)
expect_rc "released-after-unreleased-pass" 0 "0.1.0" "$REL_MATCH"
# 3. Released heading first == VERSION passes
expect_rc "released-first-pass" 0 "0.1.0" "$REL_MATCH_FIRST"
# 4. Released heading != VERSION fails
expect_rc "released-mismatch" 1 "0.1.0" "$REL_MISMATCH"
# 5. Malformed VERSION (v-prefix) fails
expect_rc "v-prefix" 1 "v0.1.0" "$UNREL"
# 6. Malformed VERSION (two-part) fails
expect_rc "two-part" 1 "0.1" "$UNREL"
# 7. Missing version file -> io fail-closed
expect_rc "missing-version" 2 "MISSING" "$UNREL"
# 8. Missing changelog -> io fail-closed
expect_rc "missing-changelog" 2 "0.1.0" "MISSING"
# 9. Changelog with no version heading fails
expect_rc "no-heading" 1 "0.1.0" "$NO_HEADING"
# 10. Empty VERSION fails
expect_rc "empty-version" 1 "" "$UNREL"

# 11. Unknown arg -> usage fail-closed
rc=0; bash "$CHECK" --bogus >/dev/null 2>"$TMP/bogus.err" || rc=$?
if [ "$rc" -eq 2 ]; then echo "ok: unknown-arg (exit 2)"; PASS=$((PASS+1));
else echo "NOT OK: unknown-arg want exit 2, got $rc:"; cat "$TMP/bogus.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi

# 12. Missing flag value -> usage fail-closed
rc=0; bash "$CHECK" --version-file >/dev/null 2>"$TMP/novalue.err" || rc=$?
if [ "$rc" -eq 2 ]; then echo "ok: missing-value (exit 2)"; PASS=$((PASS+1));
else echo "NOT OK: missing-value want exit 2, got $rc:"; cat "$TMP/novalue.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi

# 13. Defaults pass on repo as-is
if (cd "$REPO" && bash "$CHECK" >/dev/null 2>"$TMP/default.err"); then
  echo "ok: repo-defaults-pass"; PASS=$((PASS+1))
else
  echo "NOT OK: repo defaults should PASS:"; cat "$TMP/default.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# 14. Multi-line VERSION (second line also valid semver) fails: whole-file check, not line grep
MULTILINE_VERSION='0.1.0
0.2.0'
expect_rc "multi-line-version" 1 "$MULTILINE_VERSION" "$UNREL"
# 15. VERSION with leading space fails
expect_rc "leading-space-version" 1 " 0.1.0" "$UNREL"
# 16. VERSION with trailing space fails
expect_rc "trailing-space-version" 1 "0.1.0 " "$UNREL"
# 17. Extra blank line fails (single trailing newline ok, already covered by cases above)
printf '0.1.0\n\n' >"$TMP/extra-blank.VERSION"
printf '%s\n' "$UNREL" >"$TMP/extra-blank.CHANGELOG.md"
rc=0; bash "$CHECK" --version-file "$TMP/extra-blank.VERSION" --changelog "$TMP/extra-blank.CHANGELOG.md" >/dev/null 2>"$TMP/extra-blank.err" || rc=$?
if [ "$rc" -eq 1 ]; then echo "ok: extra-blank-line (exit 1)"; PASS=$((PASS+1));
else echo "NOT OK: extra-blank-line want exit 1, got $rc:"; cat "$TMP/extra-blank.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
