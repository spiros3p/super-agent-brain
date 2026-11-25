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

if [ "$BAD" -eq 0 ]; then
  echo "executor-preflight: PASS: all checks green (dir=$DIR)"
else
  echo "executor-preflight: FAIL: one or more checks failed (dir=$DIR)" >&2
  exit 1
fi
