#!/usr/bin/env bash
# bootstrap.sh - clone or fetch all platform services into this workspace.
# Reads workspace.conf (dir|remote lines). Never submodules. Idempotent.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
CONF="$HERE/scripts/workspace.conf"

if [[ ! -f "$CONF" ]]; then
  echo "ERROR: $CONF not found." >&2
  exit 1
fi

while IFS='|' read -r dir remote; do
  # skip blank lines and comments
  [[ -z "${dir:-}" || "$dir" =~ ^# ]] && continue
  if [[ "$remote" == FILL* || -z "${remote:-}" ]]; then
    echo "SKIP  $dir (remote not filled yet - see SETUP.md Phase 1)"
    continue
  fi
  target="$HERE/$dir"
  if [[ -d "$target/.git" ]]; then
    echo "FETCH $dir"
    git -C "$target" fetch --prune --quiet
  else
    echo "CLONE $remote -> $dir"
    git clone "$remote" "$target"
  fi
done < "$CONF"

echo "Done. Zero worktrees: executors run in the repo main checkout on branch opencode/<ticket>"
