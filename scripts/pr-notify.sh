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
GH_AGENT_BIN="${GH_AGENT:-$ROOT/scripts/gh-agent.sh}"
JSON="$("$GH_AGENT_BIN" pr view "$PR" --repo "$REPO" --json url,title,headRefName,state)"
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
