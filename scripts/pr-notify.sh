#!/bin/sh
# Notify the owner in Telegram ACTION that a PR needs review/merge.
# Usage: scripts/pr-notify.sh <owner/repo> <pr-number> "<context>"
# context = what changed, why, evidence, risk; 2-3 short lines
set -eu
REPO="${1:?owner/repo required}"
PR="${2:?pr number required}"
CONTEXT="${3:?context required: what changed, why, evidence, risk}"
JSON="$(gh pr view "$PR" --repo "$REPO" --json url,title,headRefName,state)"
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
