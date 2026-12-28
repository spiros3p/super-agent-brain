#!/usr/bin/env bash
# Pre-transport gate for release prep. Fail-closed: any unknown state fails.
# Usage: release-guard.sh <version> <ticket>
#   version: v0.15.0 or 0.15.0 (checked against package.json "version";
#            or, if RELEASE_CMD_<SLUG> is set in the brain
#            scripts/workspace.conf, verified by that command with env
#            RELEASE_VERSION=<version without v> — see below)
#   ticket:  release-<repo-slug>-v<version> (exact; repo-slug from
#            git-common-dir parent basename, worktree-aware).
# Run from the repo toplevel. Absolute path:
#   <platform-root>/scripts/release-guard.sh <version> <ticket>
set -euo pipefail

fail() {
  echo "release-guard: FAIL: $*" >&2
  exit 1
}

[ "$#" -eq 2 ] || fail "usage: release-guard.sh <version> <ticket>"
VERSION_ARG="$1"
TICKET="$2"

if ! [[ "$VERSION_ARG" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.-]+)?$ ]]; then
  fail "version must be vX.Y.Z or X.Y.Z (got: $VERSION_ARG)"
fi
if ! [[ "$TICKET" =~ ^[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)*$ ]]; then
  fail "ticket must be kebab-case, dots allowed for versions (got: $TICKET)"
fi
EXPECTED="${VERSION_ARG#v}"

lower="$(printf '%s' "$EXPECTED" | tr '[:upper:]' '[:lower:]')"
case "$lower" in
  *-*) fail "prerelease suffix not allowed on stable release (got: $VERSION_ARG)" ;;
esac

REPO_TOP="$(git rev-parse --show-toplevel 2>/dev/null)" \
  || fail "not inside a git worktree"
[ -n "$REPO_TOP" ] || fail "could not resolve repo toplevel"
[ -d "$REPO_TOP/.git" ] || [ -f "$REPO_TOP/.git" ] \
  || fail "toplevel has no .git: $REPO_TOP"

COMMON_DIR="$(git -C "$REPO_TOP" rev-parse --git-common-dir 2>/dev/null)" \
  || fail "could not resolve git-common-dir"
case "$COMMON_DIR" in
  /*) ;;
  *) COMMON_DIR="$REPO_TOP/$COMMON_DIR" ;;
esac
REPO_SLUG="$(basename "$(dirname "$COMMON_DIR")")"
[ -n "$REPO_SLUG" ] || fail "could not resolve repo slug"
EXPECTED_TICKET="release-${REPO_SLUG}-v${EXPECTED}"
[ "$TICKET" = "$EXPECTED_TICKET" ] \
  || fail "ticket must equal $EXPECTED_TICKET (got: $TICKET)"

BRANCH="$(git -C "$REPO_TOP" rev-parse --abbrev-ref HEAD 2>/dev/null)" \
  || fail "could not resolve current branch"
if [ "$BRANCH" != "dev" ] && [ "$BRANCH" != "opencode/$TICKET" ]; then
  fail "must run on dev or opencode/$TICKET (current: $BRANCH)"
fi
if ! git -C "$REPO_TOP" rev-parse --verify --quiet origin/dev >/dev/null 2>&1; then
  fail "origin/dev not found; fetch before transport"
fi
if ! git -C "$REPO_TOP" merge-base --is-ancestor origin/dev HEAD 2>/dev/null; then
  fail "branch $BRANCH does not contain origin/dev; sync from dev before transport"
fi

# Platform-root authenticity (audit-p0 B7, above the RELEASE_CMD exec
# below and the tree gates after it): the guard must live in the brain
# platform root, never inside the repo being released, so a repo-local
# guard copy cannot supply its own workspace.conf RELEASE_CMD.
SCRIPT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
case "$SCRIPT_ROOT/" in
  "$REPO_TOP/"*)
    fail "must run platform-root guard ($SCRIPT_ROOT inside repo top $REPO_TOP); repo copy cannot use repo log" ;;
esac
if [ ! -f "$SCRIPT_ROOT/ORCHESTRATOR.md" ] || [ ! -f "$SCRIPT_ROOT/scripts/workspace.conf" ]; then
  fail "must run platform-root guard ($SCRIPT_ROOT is not a platform root); copied guard cannot use forged log"
fi
PLATFORM_ROOT="$SCRIPT_ROOT"

# Per-repo release command (audit-p0 B7 / P1-9; execution moved ahead of
# the tree gates): RELEASE_CMD_<SLUG> in the brain
# scripts/workspace.conf, SLUG = conf_slug_of repo_slug_of REPO_TOP
# (unified git-common-dir slug, same helper as executor-preflight.sh, so
# a linked worktree uses its main repo's slug). Run NOW — after the
# pure ticket/branch/ancestry checks above, BEFORE the allowed-paths,
# whitespace, changelog-heading and dispatch-log gates — so files the
# command creates or edits are validated downstream instead of
# bypassing the tree gates. Exit 0 replaces ONLY the
# package.json/package-lock.json version checks below (all other gates
# unchanged); a failing command fails here, naming it. Unset/empty:
# package.json path.
RELEASE_CMD=""
RELEASE_KEY="RELEASE_CMD_"
if [ -r "$SCRIPT_ROOT/scripts/conf-lib.sh" ]; then
  # shellcheck source=conf-lib.sh
  # shellcheck disable=SC1091
  . "$SCRIPT_ROOT/scripts/conf-lib.sh"
fi
if [ -r "$SCRIPT_ROOT/scripts/ledger-lib.sh" ]; then
  # shellcheck source=ledger-lib.sh
  # shellcheck disable=SC1091
  . "$SCRIPT_ROOT/scripts/ledger-lib.sh"
fi
if command -v conf_slug_of >/dev/null 2>&1 && command -v repo_slug_of >/dev/null 2>&1 && command -v conf_value >/dev/null 2>&1; then
  RELEASE_SLUG="$(conf_slug_of "$(repo_slug_of "$REPO_TOP")")"
  if [ -n "$RELEASE_SLUG" ]; then
    RELEASE_KEY="RELEASE_CMD_${RELEASE_SLUG}"
    RELEASE_CMD="$(conf_value "$SCRIPT_ROOT/scripts/workspace.conf" "$RELEASE_KEY")"
  fi
fi
if [ -n "$RELEASE_CMD" ]; then
  (cd "$REPO_TOP" && RELEASE_VERSION="$EXPECTED" bash -c "$RELEASE_CMD") \
    || fail "release command failed: $RELEASE_KEY=$RELEASE_CMD (RELEASE_VERSION=$EXPECTED)"
fi

is_allowed() {
  case "$1" in
    CHANGELOG.md|package.json|package-lock.json|docs/RELEASE_RUNBOOK.md) return 0 ;;
    *) return 1 ;;
  esac
}

COMMITTED="$(git -C "$REPO_TOP" diff --name-only --diff-filter=ACDMRTUXB origin/dev...HEAD 2>/dev/null)" \
  || fail "git diff origin/dev...HEAD failed"
STAGED="$(git -C "$REPO_TOP" diff --cached --name-only --diff-filter=ACDMRTUXB 2>/dev/null)" \
  || fail "git diff --cached failed"
UNSTAGED="$(git -C "$REPO_TOP" diff --name-only --diff-filter=ACDMRTUXB 2>/dev/null)" \
  || fail "git diff failed"
UNTRACKED="$(git -C "$REPO_TOP" ls-files --others --exclude-standard 2>/dev/null)" \
  || fail "git ls-files failed"

_rc_out="$(git -C "$REPO_TOP" diff --name-status --diff-filter=RC origin/dev...HEAD 2>/dev/null)" \
  || fail "git diff (rename/copy, committed) failed"
[ -z "$_rc_out" ] || fail "rename/copy not allowed in committed range (touch only release files in place)"
_rc_out="$(git -C "$REPO_TOP" diff --cached --name-status --diff-filter=RC 2>/dev/null)" \
  || fail "git diff (rename/copy, staged) failed"
[ -z "$_rc_out" ] || fail "rename/copy not allowed in staged changes"
_rc_out="$(git -C "$REPO_TOP" diff --name-status --diff-filter=RC 2>/dev/null)" \
  || fail "git diff (rename/copy, unstaged) failed"
[ -z "$_rc_out" ] || fail "rename/copy not allowed in unstaged changes"

ALL_PATHS="$(printf '%s\n%s\n%s\n%s\n' "$COMMITTED" "$STAGED" "$UNSTAGED" "$UNTRACKED")"
HAVE_CHANGE=0
while IFS= read -r path; do
  [ -n "$path" ] || continue
  HAVE_CHANGE=1
  is_allowed "$path" \
    || fail "disallowed change: $path (allowed: CHANGELOG.md package.json package-lock.json docs/RELEASE_RUNBOOK.md)"
done <<<"$ALL_PATHS"
[ "$HAVE_CHANGE" = "1" ] || fail "no changes vs origin/dev"

git -C "$REPO_TOP" diff --check origin/dev...HEAD \
  || fail "git diff --check origin/dev...HEAD found whitespace errors"
git -C "$REPO_TOP" diff HEAD --check \
  || fail "git diff HEAD --check found whitespace errors"

GUARD_TMP="$(mktemp -d "${TMPDIR:-/tmp}/release-guard.XXXXXX")" \
  || fail "could not create temp dir"
trap 'rm -rf "$GUARD_TMP"' EXIT INT TERM

# With RELEASE_CMD set the package.json/package-lock.json fetch+version
# checks are skipped (the command verifies the version); CHANGELOG fetch
# and checks below always run. Unset: fetch order/messages unchanged.
if [ -z "$RELEASE_CMD" ]; then
  git -C "$REPO_TOP" cat-file -e HEAD:package.json 2>/dev/null \
    || fail "missing package.json at $REPO_TOP/package.json"
  git -C "$REPO_TOP" show HEAD:package.json >"$GUARD_TMP/package.json" 2>/dev/null \
    || fail "missing package.json at $REPO_TOP/package.json"
  git -C "$REPO_TOP" cat-file -e HEAD:package-lock.json 2>/dev/null \
    || fail "missing package-lock.json at $REPO_TOP/package-lock.json"
  git -C "$REPO_TOP" show HEAD:package-lock.json >"$GUARD_TMP/package-lock.json" 2>/dev/null \
    || fail "missing package-lock.json at $REPO_TOP/package-lock.json"
fi
git -C "$REPO_TOP" cat-file -e HEAD:CHANGELOG.md 2>/dev/null \
  || fail "missing CHANGELOG.md at $REPO_TOP/CHANGELOG.md"
git -C "$REPO_TOP" show HEAD:CHANGELOG.md >"$GUARD_TMP/CHANGELOG.md" 2>/dev/null \
  || fail "missing CHANGELOG.md at $REPO_TOP/CHANGELOG.md"

json_get() {
  f="$1"; expr="$2"
  if command -v jq >/dev/null 2>&1; then
    jq -r "$expr // empty" "$f" 2>/dev/null
  else
    python3 - "$f" "$expr" <<'PY' 2>/dev/null
import json,sys
f,expr=sys.argv[1],sys.argv[2]
d=json.load(open(f))
if expr=='.version':
  print(d.get("version",""))
elif expr=='.packages[""].version':
  print(d.get("packages",{}).get("",{}).get("version",""))
PY
  fi
}

# RELEASE_CMD (when set) already ran above, before the tree gates; its
# exit 0 replaces the package.json/package-lock.json version checks here.
if [ -z "$RELEASE_CMD" ]; then
PKG="$GUARD_TMP/package.json"
ACTUAL="$(json_get "$PKG" '.version')" \
  || fail "could not parse package.json version"
[ -n "$ACTUAL" ] || fail "package.json has no version field"
[ "$ACTUAL" = "$EXPECTED" ] \
  || fail "package.json version $ACTUAL != requested $EXPECTED ($VERSION_ARG)"

LOCK="$GUARD_TMP/package-lock.json"
LOCK_VER="$(json_get "$LOCK" '.version')" \
  || fail "could not parse package-lock.json version"
[ -n "$LOCK_VER" ] || fail "package-lock.json has no root version field"
[ "$LOCK_VER" = "$EXPECTED" ] \
  || fail "package-lock.json version $LOCK_VER != requested $EXPECTED ($VERSION_ARG)"
LOCK_PKG_VER="$(json_get "$LOCK" '.packages[""].version')" \
  || fail "could not parse package-lock.json packages[\"\"].version"
[ -n "$LOCK_PKG_VER" ] || fail "package-lock.json has no packages[\"\"].version field"
[ "$LOCK_PKG_VER" = "$EXPECTED" ] \
  || fail "package-lock.json packages[\"\"].version $LOCK_PKG_VER != requested $EXPECTED ($VERSION_ARG)"
fi

CHANGELOG="$GUARD_TMP/CHANGELOG.md"
ESCAPED="$(printf '%s' "$EXPECTED" | sed 's/\./\\./g')"
HEAD_LINE="$(grep -En "^##[[:space:]]+\\[?v?$ESCAPED\\]?([[:space:]]|$)" "$CHANGELOG" | head -n1 | cut -d: -f1 || true)"
[ -n "$HEAD_LINE" ] || fail "CHANGELOG.md has no ## heading for $EXPECTED"
if grep -Eq "^##[[:space:]]+\\[?v?$ESCAPED-[0-9A-Za-z.-]+" "$CHANGELOG"; then
  fail "CHANGELOG.md heading for $EXPECTED must not carry a prerelease suffix"
fi
if ! awk -v h="$HEAD_LINE" 'NR>h{if(/^##[[:space:]]/)exit(found?0:1);if(/[^[:space:]]/)found=1}END{exit(found?0:1)}' "$CHANGELOG"; then
  fail "CHANGELOG.md heading for $EXPECTED has empty body"
fi

FOUND_LOG="$PLATFORM_ROOT/.opencode-exec/dispatch-log.tsv"
if [ ! -f "$FOUND_LOG" ] && [ ! -f "$FOUND_LOG.1.gz" ] && [ ! -f "$FOUND_LOG.2.gz" ] && [ ! -f "$FOUND_LOG.3.gz" ]; then
  fail "no dispatch-log.tsv at platform root: $FOUND_LOG (repo-top logs not consulted)"
fi
# Scan across rotated generations via ledger_rows (ledger-lib.sh, B8):
# current + .1.gz..3.gz, so a build row that rotated out of the
# current file still satisfies the platform-root log gate.
if command -v ledger_rows >/dev/null 2>&1; then
  _log_rows_ok=1
  ledger_rows "$FOUND_LOG" | awk -F'\t' -v t="$TICKET" '($3 == "build" || $3 == "build-fallback") && $7 == t { found=1 } END { exit(found ? 0 : 1) }' || _log_rows_ok=0
  [ "$_log_rows_ok" = "1" ] \
    || fail "no build row for ticket $TICKET in $FOUND_LOG (platform-root only; repo-top logs not consulted)"
else
  awk -F'\t' -v t="$TICKET" '($3 == "build" || $3 == "build-fallback") && $7 == t { found=1 } END { exit(found ? 0 : 1) }' "$FOUND_LOG" \
    || fail "no build row for ticket $TICKET in $FOUND_LOG (platform-root only; repo-top logs not consulted)"
fi

echo "release-guard: PASS: version=$VERSION_ARG ticket=$TICKET branch=$BRANCH repo=$REPO_TOP log=$FOUND_LOG (log source: platform-root only)"
