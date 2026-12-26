#!/usr/bin/env bash
# Pre-dispatch gate for orchestrator dispatches. Fail-closed: any unknown
# state fails before any executor starts. Zero-worktree rule (ADR-009):
# executors run in the repo main checkout (or the platform root for brain
# tickets), never in a persistent worktree.
# Usage:
#   dispatch-guard.sh --lane <lane> --ticket <short> --task-class <class>
#     [--dir <main-dir>] [--remote --repo <owner/repo> --model <lane-model>]
#     [--architect-reason <text> | --flagship-reason <text>] [--batch]
#     [--agent <a>] [--owner-confirmation <text>]
# Rules enforced (see ROUTING.md lane resolution):
#   * lane file must exist in <root>/opencode/models/<lane>.json
#   * model/agent are lane-derived: --agent always rejected; --model rejected
#     locally, required remotely and must equal the lane file .model
#   * task-class allowlist + flagship reason on resolved gemini-4-argon
#   * review protocol both directions (review lane <-> review class)
#   * remote review forbidden: review/planning/decisions stay local (remote allows build plus read-only audits/architect)
#   * remote needs --repo + --model, forbids --dir (remote has no local dir)
#   * local --dir must be a repo main checkout (scripts/workspace.conf) or
#     the platform root for brain tickets, and the tree must be clean
#   * smoke then batch: --batch requires a prior smoke row for the ticket
#     in ${OPENCODE_EXEC_STATE:-<root>/.opencode-exec}/dispatch-log.tsv
# Exit 64 on policy violation (matches opencode-exec.sh), 1 on internal error.
set -euo pipefail

fail() {
  echo "dispatch-guard: FAIL: $*" >&2
  exit 64
}

ROOT="${DISPATCH_GUARD_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=conf-lib.sh
. "$SCRIPT_DIR/conf-lib.sh"
LANE=""
TICKET=""
TASK_CLASS="unknown"
DIR=""
REMOTE=0
REPO=""
BATCH=0
ARCHITECT_REASON=""
OWNER_CONFIRMATION=""
OWNER_CONFIRMATION_SET=0
MODEL_OVERRIDE=""
AGENT_OVERRIDE=""
ALLOW_LARGE_DIFF=0
PREFLIGHT="${OPENCODE_EXEC_PREFLIGHT:-0}"

usage() {
  cat <<EOF >&2
usage: $(basename "$0") --lane <lane> --ticket <short> --task-class <class> [--dir <main-dir>] [--remote --repo <owner/repo> --model <lane-model>] [--architect-reason <text>|--flagship-reason <text>] [--batch] [--preflight] [--allow-large-diff] [--owner-confirmation <text>]
  --owner-confirmation <text> passthrough evidence for a HIGH-risk brief (scripts/check-brief-risk.sh); non-empty if present; opencode-exec.sh enforces, this guard does not
  --preflight runs scripts/executor-preflight.sh --dir <main-dir> (local only, opt-in; same as OPENCODE_EXEC_PREFLIGHT=1)
  --allow-large-diff permits a ticket branch that differs from refs/remotes/origin/<base> by more than the sanity threshold (3000 changed lines, counting only the branch's own changes against the merge base; not a wrong-base guard - the recorded-base check catches a wrong base)
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --lane) LANE="${2:?--lane needs a value}"; shift 2 ;;
    --ticket) TICKET="${2:?--ticket needs a value}"; shift 2 ;;
    --task-class) TASK_CLASS="${2:?--task-class needs a value}"; shift 2 ;;
    --dir) DIR="${2:?--dir needs a value}"; shift 2 ;;
    --remote) REMOTE=1; shift ;;
    --repo) REPO="${2:?--repo needs a value}"; shift 2 ;;
    --worktree) fail "refusing --worktree: removed by ADR-009; local uses --dir <main-dir>, remote needs only --repo + --model" ;;
    --batch) BATCH=1; shift ;;
    --architect-reason) ARCHITECT_REASON="${2:?--architect-reason needs a value}"; shift 2 ;;
    --flagship-reason) ARCHITECT_REASON="${2:?--flagship-reason needs a value}"; shift 2 ;;
    --model) MODEL_OVERRIDE="${2:?--model needs a value}"; shift 2 ;;
    --agent) AGENT_OVERRIDE="${2:?--agent needs a value}"; shift 2 ;;
    --owner-confirmation) [ "$#" -ge 2 ] || fail "--owner-confirmation needs a value"; OWNER_CONFIRMATION="$2"; OWNER_CONFIRMATION_SET=1; shift 2 ;;
    --preflight) PREFLIGHT=1; shift ;;
    --allow-large-diff) ALLOW_LARGE_DIFF=1; shift ;;
    -h|--help) usage; exit 64 ;;
    -*) fail "unknown flag $1" ;;
    *) fail "unexpected arg $1" ;;
  esac
done

[ -n "$LANE" ] || fail "--lane is required"
[ -n "$TICKET" ] || fail "--ticket is required"
# --owner-confirmation passthrough only: non-empty if present; the HIGH-risk
# brief gate itself is enforced by opencode-exec.sh, never here.
if [ "$OWNER_CONFIRMATION_SET" = "1" ] && [ -z "${OWNER_CONFIRMATION//[[:space:]]/}" ]; then
  fail "--owner-confirmation needs a non-empty value"
fi
[[ "$TICKET" =~ ^[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)*$ ]] || fail "ticket must be kebab-case, dots allowed for versions: $TICKET"

# Lane-derived model/agent: lane file is the source. --agent always rejected.
# --model rejected locally; required remotely and must equal the lane file.
if [ "$REMOTE" = "0" ]; then
  [ -z "$MODEL_OVERRIDE" ] || fail "refusing --model override ($MODEL_OVERRIDE): model is lane-derived from opencode/models/$LANE.json; local never passes --model"
fi
[ -z "$AGENT_OVERRIDE" ] || fail "refusing --agent override ($AGENT_OVERRIDE): agent is lane-derived from opencode/models/$LANE.json"

LANE_FILE="$ROOT/opencode/models/$LANE.json"
[ -f "$LANE_FILE" ] || fail "unknown lane: $LANE (missing $LANE_FILE)"
lane_get() {
  if command -v jq >/dev/null 2>&1; then
    jq -r "$2 // empty" "$1" 2>/dev/null
  else
    python3 - "$1" "$2" <<'PY' 2>/dev/null
import json,sys
f,expr=sys.argv[1],sys.argv[2]
d=json.load(open(f))
if expr=='.agent':
  print(d.get("agent",""))
elif expr=='.model':
  print(d.get("model",""))
elif expr=='.variant':
  print(d.get("variant",""))
PY
  fi
}
AGENT="$(lane_get "$LANE_FILE" '.agent')"
MODEL="$(lane_get "$LANE_FILE" '.model')"
[ -n "$MODEL" ] || fail "lane $LANE has no model"
[[ "$MODEL" == */* ]] || fail "lane model must be provider/model: $MODEL"
[[ "$MODEL" != *"#"* ]] || fail "lane model must not contain #variant: $MODEL"
case "$AGENT" in
  build|plan) ;;
  *) fail "lane $LANE has bad agent: $AGENT" ;;
esac
CUSTOM_PROVIDERS="${ALLOWED_PROVIDERS:-$(custom_providers "$ROOT")}"
case "$MODEL" in
  opencode-go/*|nvidia/*) ;;
  opencode/deepseek-v4.1-flash-free) ;;
  opencode/*) fail "only the free Zen model is allowed: $MODEL" ;;
  *)
    MODEL_PROV="${MODEL%%/*}"
    case ",$CUSTOM_PROVIDERS," in
      *",$MODEL_PROV,"*|*",$MODEL,"*) ;;
      *) fail "unsupported model provider: $MODEL" ;;
    esac
    ;;
esac

# Remote transport passes the exact lane-file model; local never passes --model.
# Missing or mismatched remote --model is a policy violation (exit 64).
if [ "$REMOTE" = "1" ]; then
  [ -n "$MODEL_OVERRIDE" ] || fail "remote dispatch needs --model $MODEL (lane=$LANE): remote transport passes the exact lane-file .model"
  [ "$MODEL_OVERRIDE" = "$MODEL" ] || fail "refusing --model mismatch ($MODEL_OVERRIDE != $MODEL): remote --model must equal opencode/models/$LANE.json .model"
fi

case "$TASK_CLASS" in
  build|fix|config|vendor|docs|ci|test|research|review|platform|architecture|planning|design|unknown) ;;
  *) fail "--task-class must be one of build|fix|config|vendor|docs|ci|test|research|review|platform|architecture|planning|design|unknown: $TASK_CLASS" ;;
esac

# Review protocol both directions (matches opencode-exec.sh).
case "$LANE" in
  review|review-*)
    [ "$TASK_CLASS" = "review" ] || fail "refusing review lane without --task-class review (lane=$LANE task_class=$TASK_CLASS)" ;;
esac
if [ "$TASK_CLASS" = "review" ]; then
  case "$LANE" in
    review|review-*) ;;
    *) fail "refusing --task-class review on non-review lane (lane=$LANE): use --lane review (or review-fallback) with --task-class review" ;;
  esac
fi

# Designer and tester lanes are exclusive both directions (matches
# opencode-exec.sh): designer runs carry --task-class design, tester runs
# carry --task-class test, and no other lane may claim those classes.
case "$LANE" in
  designer|designer-*)
    [ "$TASK_CLASS" = "design" ] || fail "refusing designer lane without --task-class design (lane=$LANE task_class=$TASK_CLASS)" ;;
  tester|tester-*)
    [ "$TASK_CLASS" = "test" ] || fail "refusing tester lane without --task-class test (lane=$LANE task_class=$TASK_CLASS)" ;;
esac
if [ "$TASK_CLASS" = "design" ]; then
  case "$LANE" in
    designer|designer-*) ;;
    *) fail "refusing --task-class design on non-designer lane (lane=$LANE): use --lane designer with --task-class design" ;;
  esac
fi
if [ "$TASK_CLASS" = "test" ]; then
  case "$LANE" in
    tester|tester-*) ;;
    *) fail "refusing --task-class test on non-tester lane (lane=$LANE): use --lane tester with --task-class test" ;;
  esac
fi

# Flagship guard on resolved model (matches opencode-exec.sh).
REASON_TRIMMED="${ARCHITECT_REASON//[[:space:]]/}"
if [[ "$ARCHITECT_REASON" == *[[:cntrl:]]* ]]; then
  fail "refusing flagship reason with control characters or newline"
fi
MODEL_LOWER="$(printf '%s' "$MODEL" | tr '[:upper:]' '[:lower:]')"
IS_FLAGSHIP=0
case "$MODEL_LOWER" in
  *gemini-4-argon*) IS_FLAGSHIP=1 ;;
esac
NEEDS_REASON=0
case "$LANE" in
  architect|architect-*) NEEDS_REASON=1 ;;
esac
if [ "$IS_FLAGSHIP" = "1" ]; then
  NEEDS_REASON=1
fi
if [ "$NEEDS_REASON" = "1" ]; then
  case "$TASK_CLASS" in
    architecture|planning|unknown) ;;
    *) fail "--task-class must be architecture|planning|unknown for flagship/architect dispatch (got: $TASK_CLASS)" ;;
  esac
fi
if [ "$NEEDS_REASON" = "1" ] && [ -z "$REASON_TRIMMED" ]; then
  fail "refusing flagship dispatch without --architect-reason/--flagship-reason: name the build blocker build cannot solve (use --lane build first)"
fi
if [ "$NEEDS_REASON" = "0" ] && [ -n "$REASON_TRIMMED" ]; then
  fail "refusing --architect-reason/--flagship-reason on non-flagship run (lane=$LANE model=$MODEL): reason only for architect lane or gemini-4-argon model"
fi

# Remote review forbidden: remote allows build/build-fallback plus the read-only audits/architect lanes; review/planning/decisions/designer/tester/seo/smoke stay local. Fail-closed parity with remote-opencode-exec.sh.
if [ "$REMOTE" = "1" ]; then
  case "$LANE" in
    review|review-*|planning|planning-*|decisions|decisions-*|designer|designer-*|tester|tester-*|seo|seo-*|smoke)
      fail "refusing remote $LANE dispatch: remote allows build/build-fallback plus the read-only audits/architect lanes; review/planning/decisions/designer/tester/seo/smoke stay local (scripts/opencode-exec.sh --lane review)" ;;
  esac
  case "$LANE" in
    build|build-fallback|audits|audits-fallback|architect|architect-fallback) ;;
    *) fail "refusing remote lane $LANE: remote allows build/build-fallback plus the read-only audits/architect lanes; review/planning/decisions/designer/tester/seo/smoke stay local" ;;
  esac
fi

# Remote main-dir flow: --remote needs --repo + --model, forbids --dir.
if [ "$REMOTE" = "1" ]; then
  [ -n "$REPO" ] || fail "remote dispatch needs --repo <owner/repo>"
  case "$REPO" in
    */*) ;;
    *) fail "remote --repo must be <owner/repo> (got: $REPO)" ;;
  esac
  [ -z "$DIR" ] || fail "refusing --dir with --remote: remote has no local dir; use --repo"
else
  [ -z "$REPO" ] || fail "refusing --repo without --remote: local dispatch uses --dir <main-dir>"
  [ -n "$DIR" ] || fail "--dir is required for local dispatch (use a repo main checkout, or the platform root for brain tickets)"
  REAL_DIR="$("$ROOT/scripts/main-dir.sh" --root "$ROOT" --dir "$DIR")" || exit 64
  git -C "$REAL_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
    || fail "not a git checkout: $REAL_DIR"
  # Dirty-tree gate: at the platform root, live orchestrator state
  # (ATTENTION.md, RISK-LOG.md) never blocks a platform dispatch; child repo
  # checks stay strict.
  _dirty_tree="$(git -C "$REAL_DIR" status --porcelain 2>/dev/null || true)"
  if [ "$REAL_DIR" = "$(cd "$ROOT" && pwd -P)" ]; then
    _dirty_tree="$(printf '%s\n' "$_dirty_tree" | grep -vE '^.. (ATTENTION|RISK-LOG)\.md$' || true)"
  fi
  if [ -n "$_dirty_tree" ]; then
    fail "refusing dirty tree at $REAL_DIR: commit or stash before dispatch"
  fi
  # Large-diff sanity at a hard-coded 3000 changed lines. The three-dot
  # diff counts only the branch's own changes against the merge base, so
  # it cannot see the wrong-base incident (branch cut from main while dev was
  # 63 ahead reported 1 insertion vs 630 deletions full-tree); the
  # recorded-base check catches a wrong base. An unrelated history (no merge
  # base) is never normal: refuse fail-closed. Refuse unless --allow-large-diff.
  _guard_branch="opencode/$TICKET"
  git -C "$REAL_DIR" remote set-head origin --auto >/dev/null 2>&1 || true
  _guard_base_ref="$(git -C "$REAL_DIR" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
  if [ -n "$_guard_base_ref" ]; then
    _guard_base="${_guard_base_ref#refs/remotes/origin/}"
  elif git -C "$REAL_DIR" rev-parse --verify --quiet refs/remotes/origin/dev >/dev/null; then
    _guard_base="dev"
  else
    _guard_base="main"
  fi
  if git -C "$REAL_DIR" rev-parse --verify --quiet "refs/heads/$_guard_branch" >/dev/null \
    && git -C "$REAL_DIR" rev-parse --verify --quiet "refs/remotes/origin/$_guard_base" >/dev/null; then
    if ! git -C "$REAL_DIR" merge-base "refs/remotes/origin/$_guard_base" "refs/heads/$_guard_branch" >/dev/null 2>&1; then
      fail "refusing dispatch: branch $_guard_branch has no merge base with origin/$_guard_base (unrelated history is never a normal dispatch); delete the branch or re-cut it from origin/$_guard_base"
    fi
    _guard_shortstat="$(git -C "$REAL_DIR" diff --shortstat "refs/remotes/origin/$_guard_base...$_guard_branch" 2>/dev/null || true)"
    _guard_changed="$(git -C "$REAL_DIR" diff --numstat "refs/remotes/origin/$_guard_base...$_guard_branch" 2>/dev/null | awk 'BEGIN{t=0} {a=$1; d=$2; if (a ~ /^[0-9]+$/) t+=a; if (d ~ /^[0-9]+$/) t+=d} END{printf "%.0f", t}')"
    _guard_max=3000
    case "$_guard_changed" in ''|*[!0-9]*) _guard_changed=0 ;; esac
    if [ "$_guard_changed" -gt "$_guard_max" ] && [ "$ALLOW_LARGE_DIFF" = "0" ]; then
      [ -n "$_guard_shortstat" ] || _guard_shortstat="(no shortstat available)"
      fail "refusing dispatch: branch $_guard_branch differs from origin/$_guard_base by $_guard_changed changed lines (max $_guard_max): $_guard_shortstat; pass --allow-large-diff to permit a large diff"
    fi
  fi
fi

# Smoke then batch: --batch requires a recent smoke row for the ticket
# (within 24h), bound to the target repo when the log row carries the
# optional repo column (col 10; writers since audit #11 stamp it). Legacy
# 9-col rows fall back to ticket+recency only.
if [ "$BATCH" = "1" ]; then
  case "$LANE" in
    smoke) fail "refusing --batch on smoke lane: smoke runs alone first, then batch" ;;
  esac
  LOG_FILE="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}/dispatch-log.tsv"
  [ -f "$LOG_FILE" ] || fail "refusing --batch: no dispatch log at $LOG_FILE, run smoke first (lane=smoke ticket=$TICKET)"
  _smoke_repo=""
  if [ "$REMOTE" = "1" ]; then
    # Smoke runs are local-only and stamp col 10 with the workspace-relative
    # main dir. Resolve owner/repo to that dir slug via workspace.conf
    # (dir|url rows; url ends /owner/repo[.git]). Unresolvable remote-only
    # repos resolve to empty and admit only legacy unstamped smoke rows.
    if [ -r "$ROOT/scripts/workspace.conf" ]; then
      _smoke_repo="$(awk -F'|' -v want="$REPO" '
        NF >= 2 {
          url=$2; sub(/\.git$/, "", url)
          if (url ~ ("/" want "$") || url ~ (":" want "$")) {
            d=$1; gsub(/^[[:space:]]+|[[:space:]]+$/, "", d); print d; exit
          }
        }' "$ROOT/scripts/workspace.conf" 2>/dev/null || true)"
    fi
  elif [ "$REAL_DIR" = "$ROOT" ]; then
    _smoke_repo="platform"
  else
    _smoke_repo="${REAL_DIR#"$ROOT"/}"
  fi
  _smoke_min=$(( $(date +%s) - 86400 ))
  # Binding: a row stamped with a repo (col 10) must match the resolved
  # repo slug; legacy rows (no col 10 / empty) admit by ticket+recency.
  # An UNRESOLVED remote repo (repo="") therefore admits only legacy rows —
  # never another repo's stamped smoke row (fail closed, review #18).
  if ! awk -F'\t' -v t="$TICKET" -v min="$_smoke_min" -v repo="$_smoke_repo" '
    $3 == "smoke" && $7 == t && ($1+0) >= min && (NF < 10 || $10 == "" || $10 == repo) { found=1 }
    END { exit(found ? 0 : 1) }' "$LOG_FILE"; then
    fail "refusing --batch: no recent (24h) smoke row for ticket $TICKET repo $_smoke_repo in $LOG_FILE; run smoke first for this repo"
  fi
fi

# Executor host preflight (opt-in, local only): --preflight or
# OPENCODE_EXEC_PREFLIGHT=1 runs scripts/executor-preflight.sh --dir <main-dir>.
# Default off so existing flows are unaffected; fail-closed when enabled.
if [ "$PREFLIGHT" = "1" ]; then
  [ "$REMOTE" = "0" ] || fail "refusing --preflight with --remote: preflight checks the local main-dir host only"
  PREFLIGHT_BIN="$ROOT/scripts/executor-preflight.sh"
  [ -x "$PREFLIGHT_BIN" ] || fail "missing preflight checker: $PREFLIGHT_BIN"
  bash "$PREFLIGHT_BIN" --dir "$REAL_DIR" \
    || fail "executor preflight failed (executor-preflight.sh --dir $REAL_DIR)"
fi

if [ "$REMOTE" = "1" ]; then
  echo "dispatch-guard: PASS: lane=$LANE agent=$AGENT model=$MODEL ticket=$TICKET task_class=$TASK_CLASS mode=remote repo=$REPO batch=$BATCH"
else
  echo "dispatch-guard: PASS: lane=$LANE agent=$AGENT model=$MODEL ticket=$TICKET task_class=$TASK_CLASS mode=local dir=$DIR batch=$BATCH"
fi
