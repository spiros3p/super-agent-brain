#!/usr/bin/env bash
# Hard gate: classifies an intended orchestrator-side action before the
# orchestrator does it directly. Fail-closed: anything outside the
# closed allowlist (AGENTS.md) is task work and must dispatch.
# Usage:
#   orchestrator-governor.sh --action <category|free-text>
#     [--ticket <short>] [--class <task-class>] [--lane <lane>] [--job-id <id>]
# Categories: read-only, merge, transport (allowed, exit 0);
#   task, owner-only (denied, exit 64 + executor command template).
# Evidence-bound ALLOW: merge requires a successful (rc=0)
# build/build-fallback outcome row for --ticket in dispatch-outcomes.tsv
# (S2 — written post-run by opencode-exec.sh; dispatch-log rows alone no
# longer count); transport additionally requires a
# release-<slug>-vX.Y.Z ticket. read-only needs none (stateless checks
# are often ticketless).
# Outcomes path: <root>/.opencode-exec/dispatch-outcomes.tsv.
# OPENCODE_EXEC_STATE is honoured only under GOVERNOR_ALLOW_TESTS=1
# (tests), never in production: pointing the evidence file at a forged
# state dir must not mint ALLOW.
# This is a pre-check: the governor cannot inspect the actual command, so
# dispatch-guard.sh / pr-merge.sh / release-guard.sh remain the enforcement
# points at dispatch, merge, and transport time.
# Free text is fail-closed and NEVER allows: keyword-scanned only to pick
# the denial class (owner-only on prod/secret-disclosure signals, else
# task). Mentions of read-only/merge/transport words in free text still
# deny. The orchestrator must name an allowlisted category explicitly
# (incident: "git status then rewrite ..." and "read ..." allowed read-only).
# Exit 64 on policy denial or bad flags (matches dispatch-guard.sh),
# 1 on internal error.
set -euo pipefail

fail() {
  echo "orchestrator-governor: FAIL: $*" >&2
  exit 64
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=ledger-lib.sh
. "$SCRIPT_DIR/ledger-lib.sh"
ACTION=""
TICKET=""
TASK_CLASS=""
LANE=""
JOB_ID=""

usage() {
  cat <<EOF >&2
usage: $(basename "$0") --action <read-only|merge|transport|task|owner-only|free-text> [--ticket <short>] [--class <task-class>] [--lane <lane>] [--job-id <id>]
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --action) ACTION="${2:?--action needs a value}"; shift 2 ;;
    --ticket) TICKET="${2:?--ticket needs a value}"; shift 2 ;;
    --class) TASK_CLASS="${2:?--class needs a value}"; shift 2 ;;
    --lane) LANE="${2:?--lane needs a value}"; shift 2 ;;
    --job-id) JOB_ID="${2:?--job-id needs a value}"; shift 2 ;;
    -h|--help) usage; exit 64 ;;
    -*) fail "unknown flag $1" ;;
    *) fail "unexpected arg $1" ;;
  esac
done

[ -n "$ACTION" ] || fail "--action is required"

if [ -n "$TICKET" ]; then
  [[ "$TICKET" =~ ^[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)*$ ]] || fail "ticket must be kebab-case, dots allowed for versions: $TICKET"
fi
if [ -n "$TASK_CLASS" ]; then
  case "$TASK_CLASS" in
    build|fix|config|vendor|docs|ci|test|research|review|platform|architecture|planning|design|unknown) ;;
    *) fail "--class must be one of build|fix|config|vendor|docs|ci|test|research|review|platform|architecture|planning|design|unknown: $TASK_CLASS" ;;
  esac
fi
if [ -n "$JOB_ID" ]; then
  case "$JOB_ID" in
    *[$' \t\n']*) fail "--job-id must not contain whitespace" ;;
  esac
fi
if [ -n "$LANE" ]; then
  [[ "$LANE" =~ ^[a-z0-9][a-z0-9-]*$ ]] || fail "lane must be kebab-case: $LANE"
fi

LOWER="$(printf '%s' "$ACTION" | tr '[:upper:]' '[:lower:]')"
CLASS=""
REASON=""
case "$LOWER" in
  read-only|readonly|read_only) CLASS="read-only"; REASON="allowlisted read-only check" ;;
  merge) CLASS="merge"; REASON="allowlisted git merge" ;;
  transport) CLASS="transport"; REASON="allowlisted transport (merge/tag/push after approval and release-guard pass)" ;;
  task) CLASS="task"; REASON="explicit task work" ;;
  owner-only|owneronly|owner_only|owner) CLASS="owner-only"; REASON="explicit owner-only work" ;;
  *)
    # Free text is fail-closed: NEVER allow directly. Only the exact
    # category tokens above may allow. Classify as owner-only on
    # disclosure/prod signals, else task.
    PADDED=" $LOWER "
    if [[ "$PADDED" == *" prod "* ]] || [[ "$PADDED" == *" production "* ]] \
      || [[ "$PADDED" == *" owner "* ]] || [[ "$PADDED" == *" telegram "* ]] \
      || [[ "$PADDED" == *" apikey "* ]] || [[ "$PADDED" == *"api key"* ]] \
      || [[ "$PADDED" == *"service-account"* ]] || [[ "$PADDED" == *"service account"* ]] \
      || [[ "$PADDED" == *"private key"* ]] || [[ "$PADDED" == *"account key"* ]] \
      || [[ "$PADDED" == *"secret"* && ( "$PADDED" == *"print"* || "$PADDED" == *"log"* || "$PADDED" == *"show"* || "$PADDED" == *"cat"* || "$PADDED" == *"email"* || "$PADDED" == *"send"* || "$PADDED" == *"exfil"* ) ]] \
      || [[ "$PADDED" == *"key"* && ( "$PADDED" == *"email"* || "$PADDED" == *"exfil"* ) ]]; then
      CLASS="owner-only"; REASON="matches owner-only signal (prod/owner/telegram/secret-or-key disclosure)"
    elif [[ "$PADDED" == *"windmill"* ]] || [[ "$PADDED" == *"workspace"* ]] \
      || [[ "$PADDED" == *"webhook"* ]] || [[ "$PADDED" == *" token "* ]] \
      || [[ "$PADDED" == *" tokens "* ]] || [[ "$PADDED" == *" user "* ]] \
      || [[ "$PADDED" == *" users "* ]] || [[ "$PADDED" == *" flow "* ]] \
      || [[ "$PADDED" == *" flows "* ]] || [[ "$PADDED" == *" script "* ]] \
      || [[ "$PADDED" == *" scripts "* ]]; then
      CLASS="task"; REASON="matches Windmill/admin signal (incident 2026-11-22): free text never allows, dispatches as task"
    elif [[ "$PADDED" == *" code "* ]] || [[ "$PADDED" == *" fix "* ]] \
      || [[ "$PADDED" == *" test "* ]] || [[ "$PADDED" == *" tests "* ]] \
      || [[ "$PADDED" == *" review "* ]] || [[ "$PADDED" == *" audit "* ]] \
      || [[ "$PADDED" == *" runbook "* ]] || [[ "$PADDED" == *" changelog "* ]] \
      || [[ "$PADDED" == *" migration "* ]] || [[ "$PADDED" == *" implement "* ]] \
      || [[ "$PADDED" == *" build "* ]] || [[ "$PADDED" == *" debug "* ]] \
      || [[ "$PADDED" == *" investigate "* ]] || [[ "$PADDED" == *" read "* ]] \
      || [[ "$PADDED" == *"git status"* ]] || [[ "$PADDED" == *"git diff"* ]] \
      || [[ "$PADDED" == *"git log"* ]] || [[ "$PADDED" == *"merge"* ]] \
      || [[ "$PADDED" == *"transport"* ]]; then
      CLASS="task"; REASON="matches task-work signal: free text never allows read-only/merge/transport, dispatches as task"
    else
      CLASS="task"; REASON="unrecognized action is task work by default (fail-closed: free text never allows)"
    fi
    ;;
esac

CTX=""
[ -n "$TICKET" ] && CTX="$CTX ticket=$TICKET"
[ -n "$TASK_CLASS" ] && CTX="$CTX class=$TASK_CLASS"
[ -n "$JOB_ID" ] && CTX="$CTX job-id=$JOB_ID"

deny_evidence() { # <msg>
  echo "orchestrator-governor: DENY: class=$CLASS reason=$1$CTX" >&2
  echo "orchestrator-governor: evidence required before acting directly; dispatch/record first, then retry" >&2
  exit 64
}

case "$CLASS" in
  merge|transport)
    [ -n "$TICKET" ] || deny_evidence "--ticket required for $CLASS evidence"
    if [ "$CLASS" = "transport" ]; then
      [[ "$TICKET" =~ ^release-[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)*-v[0-9]+\.[0-9]+\.[0-9]+$ ]] \
        || deny_evidence "transport ticket must match release-<slug>-vX.Y.Z"
    fi
    GOV_STATE="$ROOT/.opencode-exec"
    if [ "${GOVERNOR_ALLOW_TESTS:-}" = "1" ] && [ -n "${OPENCODE_EXEC_STATE:-}" ]; then
      GOV_STATE="$OPENCODE_EXEC_STATE"
    fi
    GOV_OUTCOMES="$GOV_STATE/dispatch-outcomes.tsv"
    # S2: only a successful (rc=0) build/build-fallback outcome row in
    # dispatch-outcomes.tsv counts (cols: ts_epoch ts_iso ticket lane
    # repo rc head_sha). Dispatch-log rows alone no longer mint ALLOW.
    if ! awk -F'\t' -v t="$TICKET" '($4=="build" || $4=="build-fallback") && $3==t && $6=="0" { f=1 } END { exit !f }' "$GOV_OUTCOMES" 2>/dev/null; then
      deny_evidence "no successful build outcome evidence for ticket $TICKET in $GOV_OUTCOMES (rc=0 build/build-fallback dispatch-outcomes row required)"
    fi
    echo "orchestrator-governor: ALLOW: class=$CLASS reason=$REASON (dispatch-outcomes evidence for $TICKET)$CTX"
    exit 0
    ;;
  read-only)
    echo "orchestrator-governor: ALLOW: class=$CLASS reason=$REASON$CTX"
    exit 0
    ;;
esac

# Denied: task or owner-only. Print the exact executor command template.
TEMPLATE_LANE="${LANE:-build}"
TEMPLATE_CLASS="${TASK_CLASS:-build}"
if [ -z "$LANE" ] && [ "$TEMPLATE_CLASS" = "review" ]; then
  TEMPLATE_LANE="review"
fi
TEMPLATE_TICKET="${TICKET:-<short>}"
{
  echo "orchestrator-governor: DENY: class=$CLASS reason=$REASON$CTX"
  echo "orchestrator-governor: orchestrator must not act directly; dispatch an executor:"
  echo "  scripts/dispatch-guard.sh --lane $TEMPLATE_LANE --ticket $TEMPLATE_TICKET --task-class $TEMPLATE_CLASS --dir <main-dir>"
  echo "  scripts/opencode-exec.sh --lane $TEMPLATE_LANE --ticket $TEMPLATE_TICKET --dir <main-dir> --task-class $TEMPLATE_CLASS -- \"<brief>\""
  echo "  scripts/orchestrator-jobs.sh record --job-id <id> --ticket $TEMPLATE_TICKET --lane $TEMPLATE_LANE"
} >&2
exit 64
