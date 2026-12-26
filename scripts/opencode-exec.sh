#!/usr/bin/env bash
# Launch one opencode executor in a repo main checkout. Keys come from the
# opencode auth file; state is isolated per ticket so concurrent executors do
# not share a session database.
# pre_exec hook point lives here (see ORCHESTRATOR.md §Lifecycle hooks).
set -euo pipefail

export SEARXNG_URL="${SEARXNG_URL:-http://searxng:8080}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=conf-lib.sh
. "$SCRIPT_DIR/conf-lib.sh"
AUTH_FILE="${OPENCODE_AUTH_FILE:-${XDG_DATA_HOME:-$HOME/.local/share}/opencode/auth.json}"
STATE_ROOT="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
OPENCODE_BIN="${OPENCODE_BIN:-$(command -v opencode || true)}"
[ -n "$OPENCODE_BIN" ] || { echo "opencode-exec: opencode not found in PATH" >&2; exit 4; }

LANE=""
TICKET=""
DIR=""
VARIANT_OVERRIDE=""
SESSION_ID=""
TITLE=""
ARCHITECT_REASON=""
OWNER_CONFIRMATION=""
TASK_CLASS="unknown"
AUTO=1
PREFLIGHT="${OPENCODE_EXEC_PREFLIGHT:-0}"

usage() {
  cat <<EOF
usage: $(basename "$0") --lane <lane> --ticket <short> --dir <main-dir> [options] -- "<task>"

required:
  --lane <name>           lane file in opencode/models/ (no .json)
  --ticket <short>        kebab-case ticket; state dir and default title
  --dir <path>            repo main checkout (scripts/workspace.conf), or the
                          platform root for brain tickets (ADR-009: no worktrees)

options:
  --variant <name>        override the lane variant
  --session-id <id>       resume an existing opencode session
  --title <text>          session title
  --architect-reason <text> required for --lane architect or any resolved
                          model containing gemini-4-argon (any lane):
                          the build blocker that justifies the flagship lane
  --flagship-reason <text> alias for --architect-reason (same guard)
  --task-class <class>    build|fix|config|vendor|docs|ci|test|research|
                           review|platform|architecture|planning|design|unknown
                           (default: unknown); recorded in last-run and log
  --owner-confirmation <text> owner evidence text authorizing a HIGH-risk
                          brief (scripts/check-brief-risk.sh); required when
                          the brief classifies HIGH, recorded in last-run only
  --no-auto               do not pass --auto (build lanes normally need it)
  --preflight             also run scripts/executor-preflight.sh --dir <main-dir>
                          before dispatch (opt-in; same as
                          OPENCODE_EXEC_PREFLIGHT=1); fail-closed when enabled
  -h, --help

Notes:
  * v2 removed `opencode run --dir`: run from the target directory
    so the session starts there (`cd "$DIR"` runs first).
  * before exec the wrapper fetches origin, requires a clean tree, and
    safe-attaches branch opencode/<ticket> (never -B); fetch failure or a
    dirty tree dies with exit 64. The brief carries the sync mandate plus
    return-to-base as the last step.
  * v2 removed `opencode run --variant`: variant is folded into
    the model string (MODEL#VARIANT joined here; variant override still accepted).
  * --model/--agent overrides are rejected (exit 64); model/agent are
    lane-derived from opencode/models/<lane>.json.
  * build lanes use the build agent; review/planning/decision/audit lanes use
    the read-only plan agent (edit and bash denied).
  * --auto only approves asks; it never overrides an explicit deny.
  * state: \$OPENCODE_EXEC_STATE or <root>/.opencode-exec/<ticket>/
EOF
}

die() {
  echo "opencode-exec: $*" >&2
  exit 64
}

# Secret-registry redaction (IDEA-047): stdin -> stdout passthrough when the
# tool is absent. Fail closed on helper failure (like the secret lint):
# buffer through temp files and die 64 on helper error, or on empty output
# for non-empty input, instead of writing truncated evidence. Helper
# stderr is NOT masked: redactor errors must surface.
secret_redact_all() {
  if [ -x "$ROOT/scripts/secret-registry.sh" ]; then
    local _in _out _rc=0
    _in="$(mktemp)" || die "secret redaction failed: cannot create temp file"
    _out="$(mktemp)" || { rm -f "$_in"; die "secret redaction failed: cannot create temp file"; }
    cat >"$_in" || { rm -f "$_in" "$_out"; die "secret redaction failed: cannot read input"; }
    "$ROOT/scripts/secret-registry.sh" redact --all <"$_in" >"$_out" || _rc=$?
    if [ "$_rc" -ne 0 ] || { [ -s "$_in" ] && [ ! -s "$_out" ]; }; then
      rm -f "$_in" "$_out"
      die "secret redaction failed (helper exit $_rc); refusing to write evidence unredacted"
    fi
    cat "$_out" || { rm -f "$_in" "$_out"; die "secret redaction failed: cannot write output"; }
    rm -f "$_in" "$_out"
  else
    cat
  fi
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --lane) LANE="${2:?--lane needs a value}"; shift 2 ;;
    --ticket) TICKET="${2:?--ticket needs a value}"; shift 2 ;;
    --dir) DIR="${2:?--dir needs a value}"; shift 2 ;;
    --model) die "refusing --model override (${2:-}): model is lane-derived from opencode/models/\$LANE.json" ;;
    --agent) die "refusing --agent override (${2:-}): agent is lane-derived from opencode/models/\$LANE.json" ;;
    --variant) VARIANT_OVERRIDE="${2:?--variant needs a value}"; shift 2 ;;
    --session-id) SESSION_ID="${2:?--session-id needs a value}"; shift 2 ;;
    --title) TITLE="${2:?--title needs a value}"; shift 2 ;;
    --architect-reason) ARCHITECT_REASON="${2:?--architect-reason needs a value}"; shift 2 ;;
    --flagship-reason) ARCHITECT_REASON="${2:?--flagship-reason needs a value}"; shift 2 ;;
    --task-class) TASK_CLASS="${2:?--task-class needs a value}"; shift 2 ;;
    --owner-confirmation) OWNER_CONFIRMATION="${2:?--owner-confirmation needs a value}"; shift 2 ;;
    --no-auto) AUTO=0; shift ;;
    --preflight) PREFLIGHT=1; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    -*) usage >&2; exit 64 ;;
    *) break ;;
  esac
done
TASK="$*"

[ -n "$LANE" ] || die "--lane is required"
[ -n "$TICKET" ] || die "--ticket is required"
[ -n "$DIR" ] || die "--dir is required"
[ -n "$TASK" ] || die "task is required (use -- before the brief)"
[[ "$TICKET" =~ ^[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)*$ ]] || die "ticket must be kebab-case, dots allowed for versions: $TICKET"

# Single-local hard gate: exclusive flock on local.lock, held for the
# lifetime of the executor (fd inherited across exec below). Checked
# first so a second local launch refuses with exit 64 before touching
# any state. The ledger (orchestrator-jobs.sh) is the orchestration
# record only; this lock is the enforcement.
command -v flock >/dev/null 2>&1 || die "missing flock (util-linux): cannot enforce single-local"
LOCK_FILE="$STATE_ROOT/local.lock"
mkdir -p "$STATE_ROOT"
exec {LOCAL_LOCK_FD}>"$LOCK_FILE" || die "cannot open lock file $LOCK_FILE"
flock -n "$LOCAL_LOCK_FD" \
  || die "second local executor denied: $LOCK_FILE is held; one local executor globally (kill then clear the active run first)"
# No explicit unlock: the fd closes (releasing the lock) when the
# executor exits. The lock file itself stays as a marker.

WORKSPACE_SLUG="${WORKSPACE_SLUG:-$(workspace_slug "$ROOT")}"
GH_AGENT_ENV="${GH_AGENT_ENV:-$HOME/.config/$WORKSPACE_SLUG/gh-agent.env}"

# Agent git identity + credentials: commits and pushes are the bot, never the
# owner. Source the 0600 bot token; use an isolated gh config per ticket.
if [ -f "$GH_AGENT_ENV" ]; then
  # shellcheck disable=SC1090
  . "$GH_AGENT_ENV"
  if [ -n "${GH_TOKEN:-}" ]; then
    export GH_TOKEN
    GH_DIR="$STATE_ROOT/$TICKET/gh"
    mkdir -p "$GH_DIR"
    chmod 700 "$GH_DIR"
    export GH_CONFIG_DIR="$GH_DIR"
    AGENT_GIT_USER="${AGENT_GIT_NAME:-${WORKSPACE_SLUG}-agent}"
    AGENT_GIT_MAIL="${AGENT_GIT_EMAIL:-${AGENT_GIT_USER}@users.noreply.github.com}"
    export GIT_AUTHOR_NAME="$AGENT_GIT_USER"
    export GIT_AUTHOR_EMAIL="$AGENT_GIT_MAIL"
    export GIT_COMMITTER_NAME="$AGENT_GIT_USER"
    export GIT_COMMITTER_EMAIL="$AGENT_GIT_MAIL"
    export GIT_CONFIG_COUNT=2
    export GIT_CONFIG_KEY_0="credential.helper"
    export GIT_CONFIG_VALUE_0="!gh auth git-credential"
    export GIT_CONFIG_KEY_1="url.https://github.com/.insteadOf"
    export GIT_CONFIG_VALUE_1="git@github.com:"
  fi
fi

LANE_FILE="$ROOT/opencode/models/$LANE.json"
[ -f "$LANE_FILE" ] || die "unknown lane: $LANE (missing $LANE_FILE)"

[ -d "$DIR" ] || die "no such directory: $DIR"
REAL_DIR="$("$ROOT/scripts/main-dir.sh" --root "$ROOT" --dir "$DIR")" \
  || die "main-dir check failed for --dir $DIR"
git -C "$REAL_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
  || die "not a git checkout: $REAL_DIR"

# Per-repo hard gate: exclusive flock on a per-repo lock, held for the
# lifetime of the executor (same pattern as local.lock). The queue
# (repo-queue.sh) is the waiting room; this lock is the enforcement:
# at most one running executor per repo.
repo_slug() {
  local rel="$1"
  if [ "$rel" = "$ROOT" ]; then
    printf 'platform'
  else
    printf '%s' "${rel#$ROOT/}" | tr '/' '_' | tr -c 'A-Za-z0-9_.-' '_'
  fi
}
REPO_LOCK_FILE="$STATE_ROOT/repo-$(repo_slug "$REAL_DIR").lock"
exec {REPO_LOCK_FD}>"$REPO_LOCK_FILE" || die "cannot open lock file $REPO_LOCK_FILE"
flock -n "$REPO_LOCK_FD" \
  || die "repo busy: $REPO_LOCK_FILE is held; one executor per repo (queue via repo-queue.sh)"

AGENT="$(jq -r '.agent // "build"' "$LANE_FILE")"
MODEL="$(jq -r '.model // empty' "$LANE_FILE")"
VARIANT="$(jq -r '.variant // empty' "$LANE_FILE")"

[ -n "$VARIANT_OVERRIDE" ] && VARIANT="$VARIANT_OVERRIDE"

case "$AGENT" in
  build|plan) ;;
  *) die "agent must be build or plan: $AGENT" ;;
esac

[ -n "$MODEL" ] || die "lane $LANE has no model"
[[ "$MODEL" == */* ]] || die "model must be provider/model: $MODEL"
[[ "$MODEL" != *"#"* ]] || die "model string must not contain #variant: $MODEL"
[[ "$VARIANT" != *"#"* ]] || die "variant must not contain #: $VARIANT"
CUSTOM_PROVIDERS="${ALLOWED_PROVIDERS:-$(custom_providers "$ROOT")}"
case "$MODEL" in
  opencode-go/*|nvidia/*) ;;
  opencode/deepseek-v4.1-flash-free) ;;
  opencode/*) die "only the free Zen model is allowed: $MODEL" ;;
  *)
    MODEL_PROV="${MODEL%%/*}"
    case ",$CUSTOM_PROVIDERS," in
      *",$MODEL_PROV,"*|*",$MODEL,"*) ;;
      *) die "unsupported model provider: $MODEL" ;;
    esac
    ;;
esac
# Incident 2026-11-19: architect (gemini-4-argon) was used for routine build,
# config, research, and review-fix work. Guard the RESOLVED model, not just
# the lane: --lane architect OR any resolved model containing gemini-4-argon
# (any lane, including planning) requires a reason.
case "$TASK_CLASS" in
  build|fix|config|vendor|docs|ci|test|research|review|platform|architecture|planning|design|unknown) ;;
  *) die "--task-class must be one of build|fix|config|vendor|docs|ci|test|research|review|platform|architecture|planning|design|unknown: $TASK_CLASS" ;;
esac

# Incident 2026-11-19 review-lane misuse: build/muse reviewed instead of the
# review lane; one PR sat unreviewed. Review is a separate lane/agent, never a
# builder doing review work. Enforce both directions; reject 64.
case "$LANE" in
  review|review-*)
    [ "$TASK_CLASS" = "review" ] || die "refusing review lane without --task-class review (lane=$LANE task_class=$TASK_CLASS): review runs need --task-class review"
    # Scoped review (AGENTS.md review protocol): the frozen mandate Scope: line
    # anchors the review; the anchored grep kills empty and mid-sentence passes.
    printf '%s\n' "$TASK" | grep -qE '^Scope: [^[:space:]]+ [^[:space:]]+' \
      || die "refusing review lane without a Scope: line (want an anchored 'Scope: <service> <file>' line carrying the frozen mandate scope)" ;;
esac
if [ "$TASK_CLASS" = "review" ]; then
  case "$LANE" in
    review|review-*) ;;
    *) die "refusing --task-class review on non-review lane (lane=$LANE): use --lane review (or review-fallback) with --task-class review" ;;
  esac
fi

# Designer and tester lanes are exclusive both directions: designer runs
# carry --task-class design, tester runs carry --task-class test, and no
# other lane may claim those classes.
case "$LANE" in
  designer|designer-*)
    [ "$TASK_CLASS" = "design" ] || die "refusing designer lane without --task-class design (lane=$LANE task_class=$TASK_CLASS)" ;;
  tester|tester-*)
    [ "$TASK_CLASS" = "test" ] || die "refusing tester lane without --task-class test (lane=$LANE task_class=$TASK_CLASS)" ;;
esac
if [ "$TASK_CLASS" = "design" ]; then
  case "$LANE" in
    designer|designer-*) ;;
    *) die "refusing --task-class design on non-designer lane (lane=$LANE): use --lane designer with --task-class design" ;;
  esac
fi
if [ "$TASK_CLASS" = "test" ]; then
  case "$LANE" in
    tester|tester-*) ;;
    *) die "refusing --task-class test on non-tester lane (lane=$LANE): use --lane tester with --task-class test" ;;
  esac
fi

REASON_TRIMMED="${ARCHITECT_REASON//[[:space:]]/}"
if [[ "$ARCHITECT_REASON" == *[[:cntrl:]]* ]]; then
  die "refusing flagship reason with control characters or newline"
fi

# TSV safety: LANE/MODEL/VARIANT must not contain whitespace or control
# characters; a tab would shift columns in dispatch-log.tsv.
for _f in "lane:$LANE" "model:$MODEL" "variant:$VARIANT"; do
  _v="${_f#*:}"
  if [[ "$_v" == *[[:cntrl:]]* ]] || [[ "$_v" == *[[:space:]]* ]]; then
    die "refusing ${_f%%:*} with whitespace or control characters"
  fi
done

IS_FLAGSHIP=0
MODEL_LOWER="$(printf '%s' "$MODEL" | tr '[:upper:]' '[:lower:]')"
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
    *) die "--task-class must be architecture|planning|unknown for flagship/architect dispatch (got: $TASK_CLASS)" ;;
  esac
fi

if [ "$NEEDS_REASON" = "1" ] && [ -z "$REASON_TRIMMED" ]; then
  die "refusing flagship dispatch without --architect-reason/--flagship-reason: name the build blocker build cannot solve (use --lane build first)"
fi
if [ "$NEEDS_REASON" = "0" ] && [ -n "$REASON_TRIMMED" ]; then
  die "refusing --architect-reason/--flagship-reason on non-flagship run (lane=$LANE model=$MODEL): reason only for architect lane or gemini-4-argon model"
fi

# Shared dirty-lines helper (Must-fix 1): at the platform root, live
# orchestrator state (ATTENTION.md, RISK-LOG.md) never blocks a dispatch
# and never blocks the post-run branch restore; child repo checks stay
# strict. Both the pre-dispatch gate and the post-run restore check use
# this helper so a dirty ATTENTION.md at the platform root still restores
# the branch after a run.
dirty_lines() {
  local _d="${1:-$REAL_DIR}"
  local _out
  _out="$(git -C "$_d" status --porcelain 2>/dev/null || true)"
  if [ "$_d" = "$(cd "$ROOT" && pwd -P)" ]; then
    _out="$(printf '%s\n' "$_out" | grep -vE '^.. (ATTENTION|RISK-LOG)\.md$' || true)"
  fi
  printf '%s' "$_out"
}

# Pre-exec gates BEFORE fetch/branch-attach: secret scan, risk gate,
# preflight, and auth check need only the brief/flags, so any refusal here
# leaves the checkout on its start branch (no ticket branch attached yet).
# Secret lint: pipe the brief through check-brief-secrets.sh; fail closed.
# Blocks dispatch on hits or on checker failure; never prints secret values.
CHECK_SECRETS="$ROOT/scripts/check-brief-secrets.sh"
[ -x "$CHECK_SECRETS" ] || die "missing secret checker: $CHECK_SECRETS"
if ! printf '%s' "$TASK" | bash "$CHECK_SECRETS" >/dev/null; then
  die "brief failed secret scan (check-brief-secrets.sh); strip secrets before dispatch"
fi

# Risk lint: pipe the brief through check-brief-risk.sh beside the secret
# scan; HIGH requires --owner-confirmation (recorded in last-run only).
# The remote path (remote-opencode-exec.sh) is intentionally NOT wired v1.
CHECK_RISK="$ROOT/scripts/check-brief-risk.sh"
[ -x "$CHECK_RISK" ] || die "missing risk checker: $CHECK_RISK"
if [ -n "$OWNER_CONFIRMATION" ] && [[ "$OWNER_CONFIRMATION" == *[[:cntrl:]]* ]]; then
  die "refusing --owner-confirmation with control characters or newline for ticket $TICKET"
fi
RISK_LEVEL=""; RISK_OUT=""; _risk_rc=0
RISK_OUT="$(printf '%s' "$TASK" | bash "$CHECK_RISK")" || _risk_rc=$?
RISK_LEVEL="$(printf '%s\n' "$RISK_OUT" | sed -n 's/^risk:[[:space:]]*\([A-Z][A-Z]*\).*/\1/p' | head -n 1)"
case "$_risk_rc:$RISK_LEVEL" in
  0:LOW|0:MED) ;;
  3:HIGH)
    if [ -z "${OWNER_CONFIRMATION//[[:space:]]/}" ]; then
      die "refusing HIGH-risk brief for ticket $TICKET (risk: HIGH; $RISK_OUT): pass --owner-confirmation '<evidence-text>' with owner approval evidence to confirm before dispatch"
    fi
    echo "opencode-exec: NOTE: ticket=$TICKET risk=HIGH proceeding with owner confirmation ($RISK_OUT)" >&2 ;;
  *) die "brief risk scan failed (check-brief-risk.sh exit $_risk_rc, level '${RISK_LEVEL:-none}') for ticket $TICKET; refusing fail-closed" ;;
esac

# Executor host preflight (opt-in): --preflight or OPENCODE_EXEC_PREFLIGHT=1.
# Fail-closed when enabled; default off so existing flows are unaffected.
if [ "$PREFLIGHT" = "1" ]; then
  PREFLIGHT_BIN="$ROOT/scripts/executor-preflight.sh"
  [ -x "$PREFLIGHT_BIN" ] || die "missing preflight checker: $PREFLIGHT_BIN"
  bash "$PREFLIGHT_BIN" --dir "$REAL_DIR" \
    || die "executor preflight failed (executor-preflight.sh --dir $REAL_DIR)"
fi

[ -r "$AUTH_FILE" ] || die "cannot read $AUTH_FILE"

# Sync + safe-attach (ADR-009): the main checkout is the executor seat.
# Fetch, require a clean tree, then attach branch opencode/<ticket> without
# ever moving it (-B is forbidden): on the right branch proceed; existing
# branch checks out as-is; missing branch is created from the base.
# Fail-closed base (incident 2026-11-24): a stale cached
# refs/remotes/origin/HEAD once cut a run from origin/main while the true
# default was dev (63 commits ahead), staging a 106-file / -62,725-line
# wrong-base diff. Refresh origin/HEAD before trusting it (ignore failure
# when offline), then verify refs/remotes/origin/$BASE exists before attach.
# Base identity uses the fully qualified refs/remotes/origin/$BASE ref so a
# stray local branch named origin/<base> cannot shadow the remote-tracking ref.
BRANCH="opencode/$TICKET"
BASE=""
git -C "$REAL_DIR" remote set-head origin --auto >/dev/null 2>&1 || true
BASE_REF="$(git -C "$REAL_DIR" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
if [ -n "$BASE_REF" ]; then
  BASE="${BASE_REF#refs/remotes/origin/}"
elif git -C "$REAL_DIR" rev-parse --verify --quiet refs/remotes/origin/dev >/dev/null; then
  BASE="dev"
else
  BASE="main"
fi
git -C "$REAL_DIR" fetch --prune origin \
  || die "fetch failed in $REAL_DIR; sync before dispatch"
BASE_HEAD_REF="$(git -C "$REAL_DIR" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
if ! git -C "$REAL_DIR" rev-parse --verify --quiet "refs/remotes/origin/$BASE" >/dev/null; then
  die "refusing dispatch in $REAL_DIR: base branch origin/$BASE does not exist (origin/HEAD=${BASE_HEAD_REF:-unknown} BASE=$BASE); report the wrong default branch and fix it before dispatch"
fi
# Recorded-base guard (incident 2026-11-24): a merge-base ancestry check
# false-refuses a merely-behind branch (base advanced after the cut), then
# lies that the merge-base is not on origin/<base>. Track the base instead:
# the wrapper records it at branch creation
# (git config branch.<name>.opencodeBase). Refuse ONLY on recorded mismatch.
# A merely-behind branch (recorded == current BASE) PASSES. Legacy branches
# with no record refuse once with the record command.
check_branch_base() {
  local _b="$1" _rec=""
  _rec="$(git -C "$REAL_DIR" config --get "branch.${_b}.opencodeBase" 2>/dev/null || true)"
  if [ -n "$_rec" ]; then
    if [ "$_rec" != "$BASE" ]; then
      die "refusing dispatch on wrong-base branch $_b in $REAL_DIR: recorded base $_rec differs from current base $BASE (expected origin/$BASE); merge origin/$BASE into $_b and rerun; the owner must authorize a resume"
    fi
  else
    die "refusing dispatch on branch $_b with no recorded base in $REAL_DIR: confirm the base is $BASE, then record it (git config branch.${_b}.opencodeBase $BASE) and rerun; the owner must authorize a resume"
  fi
}
# Dirty-tree gate: at the platform root, live orchestrator state
# (ATTENTION.md, RISK-LOG.md) never blocks a platform dispatch; child repo
# checks stay strict.
_dirty_tree="$(dirty_lines "$REAL_DIR")"
if [ -n "$_dirty_tree" ]; then
  die "refusing dirty tree at $REAL_DIR: commit or stash before dispatch"
fi
CURRENT_BRANCH="$(git -C "$REAL_DIR" branch --show-current 2>/dev/null || true)"
START_BRANCH="$CURRENT_BRANCH"
BRANCH_CREATED=0
# Post-attach pre-exec failures (redaction/config die) would strand the
# checkout on the ticket branch; the EXIT trap below restores START_BRANCH
# (tree-clean, as post-run restore) and deletes a branch this run created.
restore_on_preexec_fail() {
  trap - EXIT
  local _target="${START_BRANCH:-$BASE}"
  if [ -z "$(dirty_lines "$REAL_DIR")" ]; then
    git -C "$REAL_DIR" checkout --quiet "$_target" 2>/dev/null || true
  fi
  if [ "$BRANCH_CREATED" = "1" ]; then
    git -C "$REAL_DIR" branch -D "$BRANCH" >/dev/null 2>&1 || true
  fi
}
if [ "$CURRENT_BRANCH" = "$BRANCH" ]; then
  check_branch_base "$BRANCH"
  trap restore_on_preexec_fail EXIT
elif git -C "$REAL_DIR" rev-parse --verify --quiet "refs/heads/$BRANCH" >/dev/null; then
  check_branch_base "$BRANCH"
  git -C "$REAL_DIR" checkout "$BRANCH" \
    || die "cannot attach existing branch $BRANCH in $REAL_DIR"
  trap restore_on_preexec_fail EXIT
else
  git -C "$REAL_DIR" checkout -b "$BRANCH" "refs/remotes/origin/$BASE" \
    || die "cannot create branch $BRANCH from origin/$BASE in $REAL_DIR"
  BRANCH_CREATED=1
  trap restore_on_preexec_fail EXIT
  git -C "$REAL_DIR" config "branch.${BRANCH}.opencodeBase" "$BASE" \
    || die "cannot record base $BASE for branch $BRANCH in $REAL_DIR"
fi

# Brief backstop: the wrapper already synced, so restate the mandate plus
# return-to-base as the last step, so the main dir rests on the default
# branch afterwards. The footer is agent-aware: build executors commit;
# read-only plan agents must not touch the tree.
if [ "$AGENT" = "plan" ]; then
  TASK="[opencode-exec sync: origin fetched; clean tree; on branch $BRANCH (base $BASE).] $TASK [End: read-only plan agent — do not edit, commit, or run git commands; wrapper restores base branch.]"
elif [ "$REAL_DIR" = "$(cd "$ROOT" && pwd -P)" ]; then
  TASK="[opencode-exec sync: origin fetched; clean tree; on branch $BRANCH (base $BASE).] $TASK [End: commit on $BRANCH and push $BRANCH to origin; if package.json or package-lock.json differ from $BASE, run npm ci before tests; last step returns the checkout to $BASE; do not stage or commit ATTENTION.md or RISK-LOG.md unless explicitly requested by the task.]"
else
  TASK="[opencode-exec sync: origin fetched; clean tree; on branch $BRANCH (base $BASE).] $TASK [End: commit on $BRANCH and push $BRANCH to origin; if package.json or package-lock.json differ from $BASE, run npm ci before tests; last step returns the checkout to $BASE.]"
fi

# (Secret scan, risk gate, preflight, and auth check ran pre-attach above.)
STATE="$STATE_ROOT/$TICKET"
mkdir -p "$STATE/data/opencode" "$STATE/state" "$STATE/cache"
ln -sfn "$AUTH_FILE" "$STATE/data/opencode/auth.json"

export XDG_DATA_HOME="$STATE/data"
export XDG_STATE_HOME="$STATE/state"
export XDG_CACHE_HOME="$STATE/cache"
export OPENCODE_DISABLE_AUTOUPDATE=1

TITLE="${TITLE:-$WORKSPACE_SLUG $LANE $TICKET}"

export OPENCODE_LANE="$LANE"
case "$LANE" in
  designer|designer-*) export OPENCODE_ROLE="designer" ;;
  tester|tester-*) export OPENCODE_ROLE="tester" ;;
  *) export OPENCODE_ROLE="build" ;;
esac
export OPENCODE_AGENT="$AGENT"
export OPENCODE_MODEL="$MODEL"
export OPENCODE_VARIANT="${VARIANT:--}"
export OPENCODE_TICKET="$TICKET"
export OPENCODE_ORCHESTRATOR_MODEL="opencode-go/deepseek-v4.1-flash"
export OPENCODE_ORCHESTRATOR_VARIANT="high"

printf 'lane=%s agent=%s model=%s variant=%s dir=%s ticket=%s session=%s task_class=%s architect_reason=%s\n' \
  "$LANE" "$AGENT" "$MODEL" "${VARIANT:--}" "$REAL_DIR" "$TICKET" "${SESSION_ID:--}" "$TASK_CLASS" "${ARCHITECT_REASON:--}" \
  | secret_redact_all >"$STATE/last-run.txt"
printf 'risk=%s\n' "$RISK_LEVEL" >>"$STATE/last-run.txt"
if [ -n "$OWNER_CONFIRMATION" ]; then
  printf 'owner_confirmation=%s\n' "$OWNER_CONFIRMATION" | secret_redact_all >>"$STATE/last-run.txt"
fi

LOG_FILE="$STATE_ROOT/dispatch-log.tsv"
if [ ! -f "$LOG_FILE" ]; then
  printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\trepo\tdir\trisk\n' >"$LOG_FILE"
fi
TS_EPOCH="$(date +%s)"
TS_ISO="$(date -u +%FT%TZ)"
REASON_LOG="${ARCHITECT_REASON//$'\t'/ }"
# Optional trailing columns (10/11/12): repo slug + main dir + brief risk
# (LOW|MED|HIGH). Readers that join reason from col 9 onward tolerate these;
# dispatch-guard --batch binds its smoke row to col 10 when present
# (legacy 9-col rows: ticket+recency only).
if [ "$REAL_DIR" = "$ROOT" ]; then
  REPO_LOG="platform"
else
  REPO_LOG="${REAL_DIR#"$ROOT"/}"
fi
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
  "$TS_EPOCH" "$TS_ISO" "$LANE" "$AGENT" "$MODEL" "${VARIANT:--}" "$TICKET" "$TASK_CLASS" "$REASON_LOG" "$REPO_LOG" "$REAL_DIR" "$RISK_LEVEL" \
  | secret_redact_all >>"$LOG_FILE"

if [ -n "$VARIANT" ]; then
  args=(run --agent "$AGENT" -m "${MODEL}#${VARIANT}")
else
  args=(run --agent "$AGENT" -m "$MODEL")
fi
[ "$AUTO" = "1" ] && args+=(--auto)
if [ -n "$SESSION_ID" ]; then
  args+=(--session "$SESSION_ID")
else
  args+=(--title "$TITLE")
fi
args+=("$TASK")

cd "$REAL_DIR"
trap - EXIT # exec is about to run; post-run restore below owns the outcome
rc=0
"$OPENCODE_BIN" "${args[@]}" || rc=$?
# Restore the pre-dispatch branch (falling back to BASE) whenever the tree
# is clean and the checkout is not already there — even if the agent
# switched branches cleanly — so runs never strand the main checkout.
_restored_current="$(git -C "$REAL_DIR" branch --show-current 2>/dev/null || true)"
_restored_dirty="$(dirty_lines "$REAL_DIR")"
RESTORE_BRANCH="${START_BRANCH:-$BASE}"
case "$RESTORE_BRANCH" in
  ""|opencode/*) RESTORE_BRANCH="$BASE" ;;
esac
if [ -z "$_restored_dirty" ] && [ "$_restored_current" != "$RESTORE_BRANCH" ]; then
  _restore_rc=0
  git -C "$REAL_DIR" checkout --quiet "$RESTORE_BRANCH" 2>/dev/null || _restore_rc=$?
  if [ "$_restore_rc" -ne 0 ]; then
    echo "opencode-exec: FAIL: could not restore branch $RESTORE_BRANCH in $REAL_DIR (checkout exit $_restore_rc); checkout left on ${_restored_current:-detached HEAD}" >&2
    exit 1
  fi
elif [ -n "$_restored_dirty" ] && [ "$_restored_current" != "$RESTORE_BRANCH" ]; then
  # Dirty finish (normal for build agents): restore skipped, but never
  # silent — the next dispatch would otherwise die on an unexplained
  # dirty tree / wrong branch. Executor exit code is preserved.
  echo "opencode-exec: WARN: checkout left on ${_restored_current:-detached HEAD} in $REAL_DIR (uncommitted changes after run); branch restore skipped — commit, stash, or check out manually before the next dispatch" >&2
fi
exit "$rc"
