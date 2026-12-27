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

# Post-clone/fetch hooks (warn-only: bootstrap must not newly fail here).
if [[ -x "$HERE/scripts/doctor.sh" ]]; then
  echo "Running doctor.sh..."
  "$HERE/scripts/doctor.sh" || echo "WARN: doctor.sh failed (continuing)"
else
  echo "doctor.sh not present yet (skipping doctor)"
fi

if [[ -x "$HERE/scripts/init.sh" ]]; then
  echo "init.sh plan (dry-run, informational):"
  "$HERE/scripts/init.sh" --dir "$HERE" --dry-run || echo "WARN: init.sh dry-run failed (continuing)"
fi

echo "Next steps:"
echo "  - Doctor: run scripts/doctor.sh if present for a health check."
echo "  - Demo: run your workspace demo/quickstart if provided (e.g. examples/demo-platform/)."
echo "  - Setup: see SETUP.md for interactive setup."
echo "Done. Zero worktrees: executors run in the repo main checkout on branch opencode/<ticket>"
