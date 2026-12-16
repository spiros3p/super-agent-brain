#!/usr/bin/env bash
# Offline test: stale ADR-018 references never come back; zero-worktree ADR
# is ADR-009 everywhere.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
rc=0
if grep -rn "ADR-018" --include="*.sh" --include="*.md" --include="*.json" --include="*.yml" --include="*.yaml" --include="*.py" --include="*.txt" "$REPO" \
  --exclude-dir=.git --exclude-dir=.opencode-exec --exclude=check-adr-refs.test.sh >/dev/null 2>&1; then
  echo "FAIL: stale ADR-018 reference found:" >&2
  grep -rn "ADR-018" --include="*.sh" --include="*.md" --include="*.json" --include="*.yml" --include="*.yaml" --include="*.py" --include="*.txt" "$REPO" \
    --exclude-dir=.git --exclude-dir=.opencode-exec --exclude=check-adr-refs.test.sh >&2
  rc=1
fi
if [ ! -f "$REPO/DECISIONS/ADR-009-zero-worktree-queued-execution.md" ]; then
  echo "FAIL: ADR-009 zero-worktree file missing" >&2
  rc=1
fi
if ! grep -q "ADR-009 | Zero worktrees" "$REPO/DECISIONS/README.md"; then
  echo "FAIL: DECISIONS/README.md missing ADR-009 row" >&2
  rc=1
fi
if [ "$rc" -eq 0 ]; then echo "ADR refs OK"; fi
exit "$rc"
