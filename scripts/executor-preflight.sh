#!/usr/bin/env bash
# Executor host preflight. Fail-closed: any missing tool fails the dispatch.
# Usage: executor-preflight.sh --dir <main-dir>
# Checks: gh auth, node, npm, main-dir node_modules presence.
# Prints PASS/FAIL per check; never prints secrets.
# Ticket-blind by design: branch/ticket assertions live in the wrapper
# (opencode-exec.sh). Still opt-in via --preflight / OPENCODE_EXEC_PREFLIGHT.
set -euo pipefail

fail() {
  echo "executor-preflight: FAIL: $*" >&2
  exit 1
}

DIR=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --dir) DIR="${2:?--dir needs a value}"; shift 2 ;;
    -h|--help) echo "usage: executor-preflight.sh --dir <main-dir>"; exit 0 ;;
    -*) fail "unknown flag $1" ;;
    *) fail "unexpected arg $1" ;;
  esac
done

[ -n "$DIR" ] || fail "--dir is required"
[ -d "$DIR" ] || fail "no such directory: $DIR"

pass() { echo "executor-preflight: PASS: $*"; }
miss() { echo "executor-preflight: FAIL: $*"; }

BAD=0
check() { # <name> <command...>
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then
    pass "$name"
  else
    miss "$name"
    BAD=1
  fi
}

# gh auth: status only, no token output.
check "gh auth" gh auth status
# node + npm present.
check "node" node --version
check "npm" npm --version

# Main dir is a git checkout.
if git -C "$DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  pass "git checkout $DIR"
else
  miss "not a git checkout: $DIR"
  BAD=1
fi

# node_modules presence: if package.json exists at repo top, node_modules must exist.
TOP="$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null || printf '%s' "$DIR")"
if [ -f "$TOP/package.json" ]; then
  if [ -d "$TOP/node_modules" ]; then
    pass "node_modules present at $TOP/node_modules"
  else
    miss "missing node_modules at $TOP/node_modules (run npm ci)"
    BAD=1
  fi
else
  pass "no package.json at $TOP; node_modules check skipped"
fi

# Per-repo verify command (audit-p0 B7 / P1-9): VERIFY_CMD_<SLUG> in the
# brain scripts/workspace.conf (SLUG via conf-lib conf_slug_of over the
# unified repo_slug_of TOP: git-common-dir parent basename, so a linked
# worktree uses its main repo's slug, fallback toplevel basename).
# Set: run via bash -c in TOP through check() (output suppressed like the
# other checks); failure sets BAD=1. Unset: skipped pass line.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
if [ -r "$SCRIPT_DIR/conf-lib.sh" ]; then
  # shellcheck source=conf-lib.sh
  # shellcheck disable=SC1091
  . "$SCRIPT_DIR/conf-lib.sh"
fi
VERIFY_CMD=""
VERIFY_KEY="VERIFY_CMD_"
if command -v conf_slug_of >/dev/null 2>&1 && command -v repo_slug_of >/dev/null 2>&1 && command -v conf_value >/dev/null 2>&1; then
  VERIFY_SLUG="$(conf_slug_of "$(repo_slug_of "$TOP")")"
  if [ -n "$VERIFY_SLUG" ]; then
    VERIFY_KEY="VERIFY_CMD_${VERIFY_SLUG}"
    VERIFY_CMD="$(conf_value "$SCRIPT_DIR/workspace.conf" "$VERIFY_KEY")"
  fi
fi
if [ -n "$VERIFY_CMD" ]; then
  run_repo_verify() { (cd "$TOP" && bash -c "$VERIFY_CMD"); }
  check "repo verify command" run_repo_verify
else
  pass "no repo verify command configured (skipped; $VERIFY_KEY unset)"
fi

if [ "$BAD" -eq 0 ]; then
  echo "executor-preflight: PASS: all checks green (dir=$DIR)"
else
  echo "executor-preflight: FAIL: one or more checks failed (dir=$DIR)" >&2
  exit 1
fi
