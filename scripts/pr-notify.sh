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
# Delivery receipt consumption (deerflow-port S4): when the per-run
# receipt for this PR's branch ticket exists and its head line matches
# the PR headRefOid, append its verdict + reviewer-model lines to the
# context. Absent/mismatched receipt -> context unchanged. State-dir
# resolution mirrors pr-merge.sh merge_outcomes_state_dir
# (OPENCODE_EXEC_STATE only under ROLE_SCOPE_ALLOW_TESTS=1, else the
# default <root>/.opencode-exec); the run-dir slug comes from
# queue-lib.sh queue_slug beside this script when present (the same
# home opencode-exec.sh uses), else the identical sed rule.
HEAD_REF_OID="$(printf '%s' "$JSON" | jq -r '.headRefOid // empty')"
case "$BRANCH" in
  opencode/*)
    _receipt_ticket="${BRANCH#opencode/}"
    if [ "${ROLE_SCOPE_ALLOW_TESTS:-}" = "1" ] && [ -n "${OPENCODE_EXEC_STATE:-}" ]; then
      _receipt_state="$OPENCODE_EXEC_STATE"
    else
      _receipt_state="$ROOT/.opencode-exec"
    fi
    if [ -r "$ROOT/scripts/queue-lib.sh" ]; then
      # shellcheck disable=SC1091
      . "$ROOT/scripts/queue-lib.sh"
      _receipt_slug="$(queue_slug "$REPO")"
    else
      _receipt_slug="$(printf '%s' "$REPO" | sed 's|/|__|g')"
    fi
    _receipt_file="$_receipt_state/runs/${_receipt_slug}__${_receipt_ticket}/receipt.md"
    if [ -n "$HEAD_REF_OID" ] && [ -f "$_receipt_file" ]; then
      _receipt_head="$(sed -n 's/^head: //p' "$_receipt_file" | head -n 1)"
      if [ "$_receipt_head" = "$HEAD_REF_OID" ]; then
        _receipt_verdict="$(grep '^verdict:' "$_receipt_file" | head -n 1 || true)"
        _receipt_model="$(grep '^reviewer model:' "$_receipt_file" | head -n 1 || true)"
        if [ -n "$_receipt_verdict" ] && [ -n "$_receipt_model" ]; then
          CONTEXT="${CONTEXT}; ${_receipt_verdict}; ${_receipt_model}"
        fi
      fi
    fi
    ;;
esac
exec python3 "$(dirname "$0")/ticket.py" pr --repo "$SHORT" --number "$PR" --title "$TITLE" --url "$URL" --branch "$BRANCH" --context "$CONTEXT"
