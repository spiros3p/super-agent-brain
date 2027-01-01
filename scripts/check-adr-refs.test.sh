#!/usr/bin/env bash
# Offline test: stale ADR-018 references never come back (its only home is the
# DECISIONS/README.md tombstone row); zero-worktree ADR is ADR-009 everywhere;
# live ADRs / ROUTING.md / REVIEW.md never cite a deleted script in
# enforcement context. Historical text is exempt: superseded ADRs keep their
# decision text as history, deleted/removed/formerly phrasing is not a live
# enforcement claim, and CHANGELOG.md is not scanned.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
rc=0
adr018_hits="$(grep -rn "ADR-018" --include="*.sh" --include="*.md" --include="*.json" --include="*.yml" --include="*.yaml" --include="*.py" --include="*.txt" "$REPO" \
  --exclude-dir=.git --exclude-dir=.opencode-exec --exclude-dir=.opencode-exec-sessions --exclude=check-adr-refs.test.sh --exclude=CHANGELOG.md \
  | grep -v "/DECISIONS/README.md:" || true)"
if [ -n "$adr018_hits" ]; then
  echo "FAIL: stale ADR-018 reference found (only the DECISIONS/README.md tombstone may name it):" >&2
  echo "$adr018_hits" >&2
  rc=1
fi
if ! grep -qE "ADR-018.*never issued" "$REPO/DECISIONS/README.md"; then
  echo "FAIL: DECISIONS/README.md missing ADR-018 tombstone row (number never issued)" >&2
  rc=1
fi
if ls "$REPO"/DECISIONS/ADR-018-*.md >/dev/null 2>&1; then
  echo "FAIL: ADR-018 file appeared (number never issued; tombstone only)" >&2
  rc=1
fi
if [ ! -f "$REPO/DECISIONS/ADR-009-zero-worktree-queued-execution.md" ]; then
  echo "FAIL: ADR-009 zero-worktree file missing" >&2
  rc=1
fi
if ! grep -qF "[ADR-009](ADR-009-zero-worktree-queued-execution.md) | Zero worktrees" "$REPO/DECISIONS/README.md"; then
  echo "FAIL: DECISIONS/README.md missing linked ADR-009 row" >&2
  rc=1
fi

# Deleted scripts must not be cited as enforcement in live ADRs, ROUTING.md,
# or REVIEW.md. Enforcement context = an enforcement verb/gate word on the
# same line; lines framed as deleted/removed/formerly/historical are exempt,
# as are superseded ADRs (historical decision text) and CHANGELOG.md.
deleted_re='dispatch-guard\.sh|opencode-exec\.sh|main-dir\.sh|pr-create\.sh|pr-gate\.sh|pr-merge\.sh|role-scope\.sh|record-verdict|check-pr-provenance\.sh|check-review-model\.sh|release-guard\.sh|owner-confirm\.sh|check-brief-risk\.sh|token-scope-check\.sh|queue-pump\.sh|repo-queue\.sh|init\.sh'
enforcement_re='enforc|gated|gate|refus|reject|fail[ -]closed|validat|prohibit|denied|denies|blocks|required|must'
for f in "$REPO"/DECISIONS/*.md "$REPO/ROUTING.md" "$REPO/REVIEW.md"; do
  [ -f "$f" ] || continue
  if grep -q '^\*\*Status\*\*: superseded' "$f"; then
    continue
  fi
  hits="$(grep -En "$deleted_re" "$f" | grep -Ei "$enforcement_re" | grep -Eiv 'deleted|removed|formerly|historical' || true)"
  if [ -n "$hits" ]; then
    echo "FAIL: deleted script cited in enforcement context in ${f#"$REPO"/}:" >&2
    echo "$hits" >&2
    rc=1
  fi
done

if [ "$rc" -eq 0 ]; then echo "ADR refs OK"; fi
exit "$rc"
