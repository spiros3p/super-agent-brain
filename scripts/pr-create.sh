#!/bin/sh
# Create a PR and append the agents/models provenance footer.
# Usage: pr-create.sh --repo owner/repo --base dev --head opencode/x \
#   --title "..." --body "..." [--reviewer "opencode / plan / model"]
set -eu
ROOT="$(cd "$(dirname "$0")" && pwd)"
REPO=""; BASE=""; HEAD=""; TITLE=""; BODY=""; REVIEWER="${PR_REVIEWER:-none yet}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) REPO="${2:?}"; shift 2 ;;
    --base) BASE="${2:?}"; shift 2 ;;
    --head) HEAD="${2:?}"; shift 2 ;;
    --title) TITLE="${2:?}"; shift 2 ;;
    --body) BODY="${2:?}"; shift 2 ;;
    --reviewer) REVIEWER="${2:?}"; shift 2 ;;
    *) echo "pr-create: unknown arg $1" >&2; exit 64 ;;
  esac
done
[ -n "$REPO" ] && [ -n "$BASE" ] && [ -n "$HEAD" ] && [ -n "$TITLE" ] && [ -n "$BODY" ] || {
  echo "pr-create: repo, base, head, title, body are required" >&2; exit 64;
}
ORCH_YML="$ROOT/../dsh/models/orchestrator.yml"
DEF_PROV="$(sed -n 's/^[[:space:]]*provider:[[:space:]]*//p' "$ORCH_YML" 2>/dev/null | head -n1 || true)"
DEF_MOD="$(sed -n 's/^[[:space:]]*model:[[:space:]]*//p' "$ORCH_YML" 2>/dev/null | head -n1 || true)"
DEF_EFF="$(sed -n 's/^[[:space:]]*reasoningEffort:[[:space:]]*//p' "$ORCH_YML" 2>/dev/null | head -n1 || true)"
ORCH_MODEL="${OPENCODE_ORCHESTRATOR_MODEL:-${DEF_PROV:+ $DEF_PROV/$DEF_MOD}}"
ORCH_MODEL="${ORCH_MODEL# }"
ORCH_MODEL="${ORCH_MODEL:-opencode-go/deepseek-v4.1-flash}"
ORCH_VARIANT="${OPENCODE_ORCHESTRATOR_VARIANT:-${DEF_EFF:-high}}"
TICKET="${OPENCODE_TICKET:-${PR_TICKET:-not recorded}}"
if [ -n "${OPENCODE_AGENT:-}" ]; then
  BUILDER="opencode / ${OPENCODE_AGENT} / ${OPENCODE_MODEL:-unknown}"
else
  BUILDER="orchestrator (platform change) / dsh"
fi
FOOTER="

---

## Agents & models

- Orchestrator: dsh / ${ORCH_MODEL} (${ORCH_VARIANT})
- Builder: ${BUILDER}
- Reviewer: ${REVIEWER}
- Ticket: ${TICKET}
"
case "$BODY" in
  *"## Agents & models"*) FULL_BODY="$BODY" ;;
  *) FULL_BODY="${BODY}${FOOTER}" ;;
esac
exec "$ROOT/gh-agent.sh" pr create --repo "$REPO" --base "$BASE" --head "$HEAD" --title "$TITLE" --body "$FULL_BODY"
