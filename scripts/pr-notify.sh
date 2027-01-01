#!/usr/bin/env bash
# Notify the owner in Telegram ACTION that a PR needs review/merge.
# Usage: scripts/pr-notify.sh <owner/repo> <pr-number> "<context>"
# context = what changed, why, evidence, risk; 2-3 short lines
set -Eeuo pipefail
trap 'echo "[ERR] line $LINENO: $BASH_COMMAND" >&2' ERR
REPO="${1:?owner/repo required}"
PR="${2:?pr number required}"
CONTEXT="${3:?context required: what changed, why, evidence, risk}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Gated env hooks (sonnet-audit-2 P2-1): pull in conf-lib's
# test_hook_allowed when absent (side-effect free; guarded for copies
# without conf-lib beside this file, where hooks stay ignored).
if ! declare -F test_hook_allowed >/dev/null 2>&1 && [ -f "$ROOT/scripts/conf-lib.sh" ]; then
  # shellcheck disable=SC1091
  . "$ROOT/scripts/conf-lib.sh"
fi
# Gated env hook (P2-1): GH_AGENT honored only under
# ROLE_SCOPE_ALLOW_TESTS=1 (test_hook_allowed); else sibling default.
GH_AGENT_BIN="$ROOT/scripts/gh-agent.sh"
if declare -F test_hook_allowed >/dev/null 2>&1 && test_hook_allowed; then
  GH_AGENT_BIN="${GH_AGENT:-$GH_AGENT_BIN}"
fi
JSON="$("$GH_AGENT_BIN" pr view "$PR" --repo "$REPO" --json url,title,headRefName,state,headRefOid)"
STATE="$(printf '%s' "$JSON" | jq -r .state)"
if [ "$STATE" != "OPEN" ]; then
  echo "PR #$PR is $STATE; no notification" >&2
  exit 0
fi
URL="$(printf '%s' "$JSON" | jq -r .url)"
TITLE="$(printf '%s' "$JSON" | jq -r .title)"
BRANCH="$(printf '%s' "$JSON" | jq -r .headRefName)"
SHORT="${REPO##*/}"
exec python3 "$(dirname "$0")/ticket.py" pr --repo "$SHORT" --number "$PR" --title "$TITLE" --url "$URL" --branch "$BRANCH" --context "$CONTEXT"
