#!/usr/bin/env bash
# Resolve a dispatch target to a repo main checkout dir. Zero-worktree rule
# (ADR-009): a local --dir must be a service main checkout listed in
# scripts/workspace.conf, or the platform root itself (brain tickets).
# Usage:
#   main-dir.sh --root <root> --dir <path>   # validate; print canonical dir
#   main-dir.sh --root <root> --repo <name>   # print main dir for a repo
# Repo names are the workspace.conf dir column; "platform" means the root.
# Exit 64 on policy violation, 1 on internal error.
set -euo pipefail

fail() {
  echo "main-dir: FAIL: $*" >&2
  exit 64
}

ROOT=""
DIR=""
REPO=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --root) ROOT="${2:?--root needs a value}"; shift 2 ;;
    --dir) DIR="${2:?--dir needs a value}"; shift 2 ;;
    --repo) REPO="${2:?--repo needs a value}"; shift 2 ;;
    -h|--help) echo "usage: main-dir.sh --root <root> (--dir <path> | --repo <name>)"; exit 0 ;;
    -*) fail "unknown flag $1" ;;
    *) fail "unexpected arg $1" ;;
  esac
done

[ -n "$ROOT" ] || fail "--root is required"
[ -d "$ROOT" ] || fail "no such root: $ROOT"
ROOT="$(cd "$ROOT" && pwd -P)"
CONF="$ROOT/scripts/workspace.conf"
[ -f "$CONF" ] || { echo "main-dir: ERROR: missing $CONF" >&2; exit 1; }
[ -n "$DIR" ] || [ -n "$REPO" ] || fail "need --dir <path> or --repo <name>"
[ -z "$DIR" ] || [ -z "$REPO" ] || fail "refusing --dir with --repo: pick one"

conf_dirs() {
  # Print the workspace.conf dir column, one per line. Skip blanks/comments.
  awk -F'|' 'NF && $1 !~ /^[[:space:]]*#/ { d=$1; gsub(/^[[:space:]]+|[[:space:]]+$/, "", d); if (d != "") print d }' "$CONF"
}

if [ -n "$REPO" ]; then
  case "$REPO" in
    *$'\t'*|*$'\n'*|*" "*) fail "bad repo name: $REPO" ;;
  esac
  if [ "$REPO" = "platform" ]; then
    printf '%s\n' "$ROOT"
    exit 0
  fi
  while IFS= read -r d; do
    if [ "$REPO" = "$d" ]; then
      [ -d "$ROOT/$d" ] || fail "repo main dir missing: $ROOT/$d"
      printf '%s\n' "$ROOT/$d"
      exit 0
    fi
  done < <(conf_dirs)
  fail "unknown repo: $REPO (not in scripts/workspace.conf; platform brain tickets use --repo platform)"
fi

[ -d "$DIR" ] || fail "no such directory: $DIR"
REAL="$(cd "$DIR" && pwd -P)"
if [ "$REAL" = "$ROOT" ]; then
  printf '%s\n' "$REAL"
  exit 0
fi
while IFS= read -r d; do
  if [ "$REAL" = "$ROOT/$d" ]; then
    printf '%s\n' "$REAL"
    exit 0
  fi
done < <(conf_dirs)
fail "--dir must be a repo main checkout or the platform root (got: $REAL)"
