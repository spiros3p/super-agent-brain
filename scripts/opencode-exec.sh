#!/usr/bin/env bash
# Launch one opencode executor in a repo main checkout. Keys come from the
# opencode auth file. Per-run evidence state (logs/transcripts/capture/
# last-run/gh) is isolated per (repo,ticket) under
# $STATE_ROOT/runs/<queue_slug(repo)>__<ticket>/ (ticket id alone collides
# when the pump runs the same ticket in two repos concurrently); the
# opencode model DB is split out (local-only-sessions R3, ADR-015):
# non-review/non-smoke lanes use a persistent per-(repo x role x ticket)
# XDG trio + deterministic id (ses_<queue_slug(repo)>_<role>_<ticket>)
# under $STATE_ROOT/sessions/<queue_slug(repo)>__<role>__<ticket>/;
# smoke ephemeral (--title); review lanes ephemeral per-run since
# P2-2 (fresh review-sessions/ dir + unique id, --session-id refused).
# Session storage at rest (audit-p0 A1, IDEA-063/P1-2): both dirs are
# created/chmod 0700 at dispatch (idempotent on existing dirs); after the
# session completes a post-run sweep redacts text transcripts/logs under
# the per-run dir in place (--all, temp+mv per file; the role-dir
# sqlite .db is outside that dir and excluded in any case — see
# secret-registry.sh header KNOWN GAPS).
# pre_exec hook point lives here (see ORCHESTRATOR.md §Lifecycle hooks).
# S2 verdict + outcomes (sonnet-phase1 S2):
# - Review lanes (review|review-fallback, local exec only) tee child
#   stdout+stderr to $STATE_ROOT/runs/<queue_slug(repo)>__<ticket>/review-output.txt (chmod 600); the
#   LAST non-empty line must be exactly `SABO_RESULT status=approved|rejected`
#   (C5 wrapper-bound: no SHA/file list from the reviewer; the wrapper
#   binds the verdict to the head recorded at dispatch, injects the
#   recorded-base..head diff into the brief, and validates bound==reviewed
#   head). Legacy `head=<40hex>` + SABO_FILES captures still parse
#   read-only. Else an 'unverified' review-outcomes row (ADR-016) + FAIL.
#   approved+bound-match+rc0 -> 'ok'; rejected -> 'rejected' (rc stays 0).
# - Per-run outcomes (ALL lanes): one row appended at the FINAL exit
#   point to $STATE_ROOT/dispatch-outcomes.tsv
#   (ts_epoch ts_iso ticket lane repo rc head_sha; repo = dispatch-log
#   col10 derivation). rc is the FINAL wrapper rc: after S1 integrity +
#   marker logic, after the scripted-commit wrapper mapping
#   (_scripted_exit 21/22/23/24 becomes the outcome rc when exec rc==0),
#   and after any restore-failure exit mapping. Head is captured into a
#   var after the scripted-commit block but BEFORE the restore checkout,
#   because the restore moves HEAD to the base branch and would lose the
#   build commit; review heads are likewise captured pre-restore.
set -euo pipefail

# SEARXNG_URL is env-only: unset stays unset (no host-local default baked
# in); hosts with a search service export it in their shell environment.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=conf-lib.sh
. "$SCRIPT_DIR/conf-lib.sh"
# shellcheck source=dispatch-rules.sh
. "$SCRIPT_DIR/dispatch-rules.sh"
# shellcheck source=scripted-commit.sh
. "$SCRIPT_DIR/scripted-commit.sh"
# shellcheck source=env-lib.sh
. "$SCRIPT_DIR/env-lib.sh"
# shellcheck source=ledger-lib.sh
. "$SCRIPT_DIR/ledger-lib.sh"
# shellcheck source=queue-lib.sh
. "$SCRIPT_DIR/queue-lib.sh"
# shellcheck source=exec-facts.sh
. "$SCRIPT_DIR/exec-facts.sh"
# shellcheck source=exec-sync.sh
. "$SCRIPT_DIR/exec-sync.sh"
# shellcheck source=exec-outcome.sh
. "$SCRIPT_DIR/exec-outcome.sh"
# shellcheck source=exec-spawn.sh
. "$SCRIPT_DIR/exec-spawn.sh"
AUTH_FILE="${OPENCODE_AUTH_FILE:-${XDG_DATA_HOME:-$HOME/.local/share}/opencode/auth.json}"
STATE_ROOT="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
# Per-spawn model timeout (sonnet-audit S5/E1): EXEC_TIMEOUT_SEC conf (default 3600, 0=off); invalid dies 64.
# shellcheck disable=SC2034 # read by spawn_executor (exec-spawn.sh)
EXEC_TIMEOUT_SEC="$(conf_value "$ROOT/scripts/workspace.conf" EXEC_TIMEOUT_SEC)"
case "$EXEC_TIMEOUT_SEC" in
  '') EXEC_TIMEOUT_SEC=3600 ;;
  *[!0-9]*)
    echo "opencode-exec: FAIL: EXEC_TIMEOUT_SEC must be a non-negative integer or 0 (got: $EXEC_TIMEOUT_SEC) in $ROOT/scripts/workspace.conf; refusing fail-closed" >&2
    exit 64 ;;
esac
if [ "$EXEC_TIMEOUT_SEC" != "0" ] && ! command -v timeout >/dev/null 2>&1; then
  echo "opencode-exec: FAIL: EXEC_TIMEOUT_SEC=$EXEC_TIMEOUT_SEC enabled but coreutils 'timeout' not found on PATH; refusing fail-closed" >&2
  exit 64
fi
# shellcheck disable=SC2034 # read by setup_run_state (exec-spawn.sh)
EXEC_MODEL_PROXY="$(conf_value "$ROOT/scripts/workspace.conf" EXEC_MODEL_PROXY)" # P2-5: 1=on, ''/0=off, else die64.
case "$EXEC_MODEL_PROXY" in ''|0) EXEC_MODEL_PROXY=0 ;; 1) ;; *) echo "opencode-exec: FAIL: EXEC_MODEL_PROXY must be 1, 0, or empty (got: $EXEC_MODEL_PROXY) in $ROOT/scripts/workspace.conf; refusing fail-closed" >&2; exit 64 ;; esac
# shellcheck disable=SC2034 # read by validate_sandbox_user (exec-spawn.sh)
EXEC_SANDBOX_USER="$(conf_value "$ROOT/scripts/workspace.conf" EXEC_SANDBOX_USER)" # P2-6a sandbox drop user (validated below; empty=off)
# shellcheck disable=SC2034 # read by validate_sandbox_user/setup_run_state (exec-spawn.sh)
EXEC_RUNTIME_ROOT="$(conf_value "$ROOT/scripts/workspace.conf" EXEC_RUNTIME_ROOT)"; [ -n "$EXEC_RUNTIME_ROOT" ] || EXEC_RUNTIME_ROOT="$(dirname "$STATE_ROOT")/.opencode-exec-sessions" # P2-6b runtime root (empty = sibling of STATE_ROOT)
validate_sandbox_user
# shellcheck disable=SC2034 # read by validate_egress (exec-spawn.sh)
EXEC_EGRESS_FIREWALL="$(conf_value "$ROOT/scripts/workspace.conf" EXEC_EGRESS_FIREWALL)"; case "$EXEC_EGRESS_FIREWALL" in ''|0) EXEC_EGRESS_FIREWALL=0 ;; 1) ;; *) echo "opencode-exec: FAIL: EXEC_EGRESS_FIREWALL must be 1, 0, or empty (got: $EXEC_EGRESS_FIREWALL) in $ROOT/scripts/workspace.conf; refusing fail-closed" >&2; exit 64 ;; esac # P2-7 egress gate: 1=on
validate_egress
# Pre-preamble brief byte-length guard (sonnet-phase1 S3): longer briefs die 64; named constant for tests.
BRIEF_MAX_BYTES=100000
OPENCODE_BIN="${OPENCODE_BIN:-$(command -v opencode || true)}"
[ -n "$OPENCODE_BIN" ] || { echo "opencode-exec: opencode not found in PATH" >&2; exit 4; }

LANE=""
TICKET=""
DIR=""
VARIANT_OVERRIDE=""
SESSION_ID=""
# shellcheck disable=SC2034 # read/written by setup_run_state (exec-spawn.sh)
ROLE=""
ROLE_DIR=""
# shellcheck disable=SC2034 # read/written by setup_run_state (exec-spawn.sh)
ROLE_SESSION_ID=""
SESSION_CREATED=0
EFFECTIVE_SESSION_ID=""
TITLE=""
ARCHITECT_REASON=""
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
  --session-id <id>       resume an existing opencode session (wins over
                          the generated per-(repo x role) session id)
  --title <text>          session title (smoke lane only)
  --architect-reason <text> required for --lane architect or any resolved
                          model matching a flagship pattern in
                          routing.json flagship_models (any lane):
                          the build blocker that justifies the flagship lane
  --flagship-reason <text> alias for --architect-reason (same guard)
  --task-class <class>    build|fix|config|vendor|docs|ci|test|research|
                           review|platform|architecture|planning|design|unknown
                           (default: unknown); recorded in last-run and log
  --owner-confirmation <reference> accepted no-op (v1 step 8a: approval
                          protocol deleted; value is recorded nowhere and gates nothing)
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
    the read-only plan agent (edit denied built-in, shell denied via injected
    OPENCODE_CONFIG_CONTENT, sensitive env reads denied with shell+grep also
    denied so env contents are unreachable; read/glob/skill/question and
    webfetch/websearch allowed; reviewers navigate via the brief's diff/file
    list + read/glob since grep is denied; post-run HEAD/content-digest
    integrity check fails a plan run that changed the checkout).
  * all lanes spawn with `opencode run --standalone` (private server per
    spawn) so the injected config + stripped env actually reach the model
    process instead of a background service reusing first-start config/env.
  * --auto only approves asks; it never overrides an explicit deny.
  * review lanes must end captured output with exactly
    SABO_RESULT status=approved|rejected as the LAST non-empty line
    (C5: status + findings only; wrapper binds to dispatch head);
    every run appends one dispatch-outcomes.tsv row
    (ts_epoch ts_iso ticket lane repo rc head_sha) carrying the FINAL
    wrapper rc (after scripted-commit mapping + restore outcome) and
    the pre-restore head.
  * trust: the wrapper injects scripts/trust-preamble.txt verbatim
    before the sync preamble on every dispatch.
  * state: \$OPENCODE_EXEC_STATE or <root>/.opencode-exec/runs/<queue_slug(repo)>__<ticket>/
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
  # shellcheck disable=SC2034 # AUTO read by build_spawn_args (exec-spawn.sh)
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
    --owner-confirmation) [ "$#" -ge 2 ] || die "--owner-confirmation needs a value"; shift 2 ;; # accepted no-op (step 8a)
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
# --title is smoke-only: persistent lanes continue via --session (explicit
# --session-id or the generated per-(repo x role) id), never a fresh title.
if [ -n "$TITLE" ] && [ "$LANE" != "smoke" ]; then
  die "--title is smoke-only (persistent lanes use --session)"
fi
# Review lanes ephemeral (P2-2): explicit --session-id refused pre-gates.
if [ -n "$SESSION_ID" ] && { [ "$LANE" = "review" ] || [ "$LANE" = "review-fallback" ]; }; then die "--session-id refused on review lanes: review sessions are ephemeral per-run (fresh session per dispatch, sonnet-audit-2 P2-2); omit --session-id"; fi
_brief_bytes="$(printf '%s' "$TASK" | wc -c)"
_brief_bytes="${_brief_bytes//[[:space:]]/}"
[ "$_brief_bytes" -le "$BRIEF_MAX_BYTES" ] \
  || die "brief too long: $_brief_bytes bytes exceeds BRIEF_MAX_BYTES=$BRIEF_MAX_BYTES (pre-preamble brief byte length); shorten the brief and re-dispatch"
# No global parallel cap (local-only-sessions R2, ADR-015): executors run
# 1-active-per-repo in parallel across repos, bounded by the machine only.
# The per-repo lock below is the only hard gate (plus the queue running
# row); the jobs ledger is record-only evidence, never enforcement.
command -v flock >/dev/null 2>&1 || die "missing flock (util-linux): cannot enforce per-repo lock"
mkdir -p "$STATE_ROOT" || die "cannot create state root $STATE_ROOT"

WORKSPACE_SLUG="${WORKSPACE_SLUG:-$(workspace_slug "$ROOT")}"
GH_AGENT_ENV="${GH_AGENT_ENV:-$HOME/.config/$WORKSPACE_SLUG/gh-agent.env}"

LANE_FILE="$ROOT/opencode/models/$LANE.json"
[ -f "$LANE_FILE" ] || die "unknown lane: $LANE (missing $LANE_FILE)"

[ -d "$DIR" ] || die "no such directory: $DIR"
REAL_DIR="$("$ROOT/scripts/main-dir.sh" --root "$ROOT" --dir "$DIR")" \
  || die "main-dir check failed for --dir $DIR"
git -C "$REAL_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
  || die "not a git checkout: $REAL_DIR"

REPO_LOCK_FILE="$STATE_ROOT/repo-$(repo_slug "$REAL_DIR").lock"
exec {REPO_LOCK_FD}>"$REPO_LOCK_FILE" || die "cannot open lock file $REPO_LOCK_FILE"
flock -n "$REPO_LOCK_FD" \
  || die "repo busy: $REPO_LOCK_FILE is held; one executor per repo (queue via repo-queue.sh)"

# Per-(repo,ticket) run state (single source; every $STATE consumer below
# follows): REPO_LOG is the dispatch-log col-10 repo key, derived here
# (before the gh dir) from REAL_DIR. $STATE_ROOT/runs/ is the parent of
# per-run dirs, so a ticket named 'runs' (…__runs) never collides; a
# ticket named 'sessions' needs no reservation either (run state sits
# under runs/, role sessions under sessions/ — no collision).
if [ "$REAL_DIR" = "$ROOT" ]; then
  REPO_LOG="platform"
else
  REPO_LOG="${REAL_DIR#"$ROOT"/}"
fi
STATE="$STATE_ROOT/runs/$(queue_slug "$REPO_LOG")__$TICKET"

# Agent git identity + credentials: commits and pushes are the bot, never the
# owner. Parse the 0600 bot token file as data; use an isolated gh config per
# run. Runs only AFTER the repo lock is held, so a refused (repo-busy)
# launch mutates no run state (this block creates $STATE/gh).
if [ -f "$GH_AGENT_ENV" ]; then
  load_env_file "$GH_AGENT_ENV" || die "cannot parse agent env file $GH_AGENT_ENV as data"
  if [ -n "${GH_TOKEN:-}" ]; then
    export GH_TOKEN
    GH_DIR="$STATE/gh"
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

AGENT="$(jq -r '.agent // "build"' "$LANE_FILE")"
MODEL="$(jq -r '.model // empty' "$LANE_FILE")"
VARIANT="$(jq -r '.variant // empty' "$LANE_FILE")"

[ -n "$VARIANT_OVERRIDE" ] && VARIANT="$VARIANT_OVERRIDE"

dr_agent_ok "opencode-exec:" exec "$LANE" "$AGENT" || exit 64
dr_model_shape_ok "opencode-exec:" exec "$LANE" "$MODEL" || exit 64
dr_variant_hash_ok "opencode-exec:" "$VARIANT" || exit 64
CUSTOM_PROVIDERS="${ALLOWED_PROVIDERS:-$(custom_providers "$ROOT")}"
dr_model_provider_ok "opencode-exec:" "$MODEL" "$CUSTOM_PROVIDERS" || exit 64
# Incident 2026-11-19: the flagship/architect model was used for routine
# build, config, research, and review-fix work. Guard the RESOLVED model,
# not just the lane: --lane architect OR any resolved model matching a
# routing.json flagship_models pattern (any lane, incl. planning) needs a
# reason.
# Task-class/lane pairing + flagship guard come from dispatch-rules.sh.
# Incident 2026-11-19: review stays a separate lane/agent, and architect is
# guarded on the RESOLVED model, not just the lane.
# Call order preserves this wrapper's historical check sequence (incl. the
# exec-only Scope: and TSV-safety checks interleaved here).
dr_task_class_ok "opencode-exec:" "$TASK_CLASS" || exit 64
dr_review_lane_ok "opencode-exec:" exec "$LANE" "$TASK_CLASS" || exit 64
case "$LANE" in
  review|review-*)
    # Scoped review (AGENTS.md review protocol): the frozen mandate Scope: line
    # anchors the review; the anchored grep kills empty and mid-sentence passes.
    grep -qE '^Scope: [^[:space:]]+ [^[:space:]]+' <<<"$TASK" \
      || die "refusing review lane without a Scope: line (want an anchored 'Scope: <service> <file>' line carrying the frozen mandate scope)" ;;
esac
dr_review_class_ok "opencode-exec:" "$LANE" "$TASK_CLASS" || exit 64
dr_designer_tester_ok "opencode-exec:" "$LANE" "$TASK_CLASS" || exit 64
dr_reason_cntrl_ok "opencode-exec:" "$ARCHITECT_REASON" || exit 64
dr_tsv_safe_ok "opencode-exec:" "$LANE" "$MODEL" "$VARIANT" || exit 64
NEEDS_REASON="$(dr_needs_reason "$LANE" "$MODEL")"
dr_flagship_class_ok "opencode-exec:" "$NEEDS_REASON" "$TASK_CLASS" || exit 64
dr_reason_presence_ok "opencode-exec:" "$NEEDS_REASON" "$ARCHITECT_REASON" "$LANE" "$MODEL" || exit 64

# run_brief_gates: secret scan + trust preamble (globals: TASK TRUST_BLOCK CHECK_SECRETS)
run_brief_gates() {
# Pre-exec gates BEFORE fetch/branch-attach: secret scan, preflight,
# and auth check need only the brief/flags, so any refusal here
# leaves the checkout on its start branch (no ticket branch attached yet).
# Secret lint: pipe the brief through check-brief-secrets.sh; fail closed.
# Blocks dispatch on hits or on checker failure; never prints secret values.
CHECK_SECRETS="$ROOT/scripts/check-brief-secrets.sh"
[ -x "$CHECK_SECRETS" ] || die "missing secret checker: $CHECK_SECRETS"
if ! printf '%s' "$TASK" | bash "$CHECK_SECRETS" >/dev/null; then
  die "brief failed secret scan (check-brief-secrets.sh); strip secrets before dispatch"
fi

# Trust preamble: single home scripts/trust-preamble.txt, injected verbatim
# before the sync preamble at assembly below. Missing/unreadable dies 64.
TRUST_FILE="$ROOT/scripts/trust-preamble.txt"
[ -r "$TRUST_FILE" ] || die "missing trust preamble: $TRUST_FILE"
TRUST_BLOCK="$(cat "$TRUST_FILE"; printf x)" || die "cannot read trust preamble: $TRUST_FILE"
TRUST_BLOCK="${TRUST_BLOCK%x}"

return 0
}

run_brief_gates
# run_preflight_gates: executor host preflight (opt-in) + auth presence.
run_preflight_gates() {
if [ "$PREFLIGHT" = "1" ]; then
  PREFLIGHT_BIN="$ROOT/scripts/executor-preflight.sh"
  [ -x "$PREFLIGHT_BIN" ] || die "missing preflight checker: $PREFLIGHT_BIN"
  bash "$PREFLIGHT_BIN" --dir "$REAL_DIR" \
    || die "executor preflight failed (executor-preflight.sh --dir $REAL_DIR)"
fi
[ -r "$AUTH_FILE" ] || die "cannot read $AUTH_FILE"
return 0
}

run_preflight_gates

sync_and_attach
# Dirty-tree gate: at the platform root, live orchestrator state
# (ATTENTION.md, RISK-LOG.md) never blocks a platform dispatch; child repo
# checks stay strict. A failed git status (E1) refuses fail-closed.
_dirty_rc=0
_dirty_tree="$(dirty_lines "$REAL_DIR")" || _dirty_rc=$?
[ "$_dirty_rc" -eq 0 ] \
  || die "git status failed (exit $_dirty_rc) in $REAL_DIR; refusing to treat tree as clean"
CURRENT_BRANCH="$(git -C "$REAL_DIR" branch --show-current 2>/dev/null || true)"
if [ -n "$_dirty_tree" ]; then
  # Crash recovery (sonnet-audit S3/E2): leftovers on THIS ticket's own
  # branch from a killed prior run are stashed + restored by
  # crash_recover_dirty (exec-sync.sh); any other dirty state refuses
  # exactly as before. (_dirty_rc is 0 here by the die above.)
  if [ "$CURRENT_BRANCH" = "opencode/$TICKET" ]; then
    crash_recover_dirty \
      || die "crash recovery failed for ticket $TICKET in $REAL_DIR; refusing to dispatch dirty — inspect manually"
  else
    die "refusing dirty tree at $REAL_DIR: commit or stash before dispatch"
  fi
fi
# shellcheck disable=SC2034 # read by restore_on_preexec_fail (exec-sync.sh) + restore_and_finish (exec-outcome.sh)
START_BRANCH="$CURRENT_BRANCH"
# shellcheck disable=SC2034 # read by restore_on_preexec_fail (exec-sync.sh)
BRANCH_CREATED=0
attach_branch

setup_run_state

build_spawn_args

cd "$REAL_DIR"
spawn_executor
# Post-run integrity for plan lanes (S1, item 3): before the review
# outcome-row block and the restore flow; a moved HEAD or changed
# content digest (tracked diff and/or pre-existing untracked contents)
# fails the run (nonzero rc, original nonzero preserved), writes no
# outcome row, and never scripted-commits (plan already excluded).
if [ "$AGENT" = "plan" ]; then
  _plan_post_digest=""; _plan_post_ok=0
  if _plan_post_digest="$(plan_snapshot_digest "$REAL_DIR" 2>/dev/null)"; then
    _plan_post_ok=1
  fi
  if [ "$PLAN_PRE_OK" -ne 1 ] || [ "$_plan_post_ok" -ne 1 ] \
     || [ "$_plan_post_digest" != "$PLAN_PRE_DIGEST" ]; then
    echo "opencode-exec: FAIL: plan lane post-run integrity check failed for ticket $TICKET in $REAL_DIR (content digest pre=${PLAN_PRE_DIGEST:-unknown} post=${_plan_post_digest:-unknown}; HEAD/diff/untracked snapshot differs from pre-run); plan runs must not modify the checkout; no review outcome recorded" >&2
    if [ "$rc" -eq 0 ]; then rc=1; fi
  fi
fi
# Transcript sweep at rest (audit-p0 A1): immediately after the session
# completes — success or failure — before every post-exec restore/exit
# path below, so no exit branch (review-outcome, scripted-commit, restore
# failure, final rc) can skip it. Best-effort: warns only, rc preserved.
sweep_session_transcripts || true
# Session-creation marker write (R3): post-spawn, only when the RAW
# spawn rc==0 (spawn_rc, captured before plan integrity may rewrite rc)
# and this run derived created (generated-id path, no pre-existing
# marker). A failed spawn leaves no marker (next run still says
# created); a write failure warns only and never changes the outcome.
# shellcheck disable=SC2154 # spawn_rc assigned by spawn_executor (exec-spawn.sh)
if [ "$LANE" != "smoke" ] && [ "$LANE" != "review" ] && [ "$LANE" != "review-fallback" ] && [ -z "$SESSION_ID" ] && [ "$SESSION_CREATED" = "1" ] && [ "$spawn_rc" -eq 0 ]; then
  : >"$ROLE_DIR/session-created" 2>/dev/null \
    || echo "opencode-exec: WARN: cannot write session-created marker in $ROLE_DIR; dispatch outcome unchanged" >&2
fi
# Runtime-facts (audit-p0 A4): append the same pre-exec block to last-run
# post-run (advisory evidence copy; redaction failure warns only and never
# changes the dispatch outcome/rc, like the transcript sweep above).
if [ -n "${RUNTIME_FACTS:-}" ]; then
  printf '%s\n' "$RUNTIME_FACTS" | secret_redact_all >>"$STATE/last-run.txt" \
    || echo "opencode-exec: WARN: could not append runtime facts to $STATE/last-run.txt; dispatch outcome unchanged" >&2
fi
# Session-creation NOTE (R3): append the note for the effective session
# id — generated id: created/continued by the marker; explicit
# --session-id: 'explicit' only (no created/continued claim). Same
# redacted append pattern as runtime facts; failure warns only and never
# changes the dispatch outcome/rc. Smoke has no persistent session: no note.
if [ "$LANE" != "smoke" ]; then
  if [ "$LANE" = "review" ] || [ "$LANE" = "review-fallback" ]; then
    printf 'session=ephemeral\n' | secret_redact_all >>"$STATE/last-run.txt" || echo "opencode-exec: WARN: could not append session note to $STATE/last-run.txt; dispatch outcome unchanged" >&2
  else
    if [ -n "$SESSION_ID" ]; then _session_note_word="explicit"; elif [ "$SESSION_CREATED" = "1" ]; then _session_note_word="created"; else _session_note_word="continued"; fi
    printf 'session=%s %s\n' "$EFFECTIVE_SESSION_ID" "$_session_note_word" | secret_redact_all >>"$STATE/last-run.txt" || echo "opencode-exec: WARN: could not append session note to $STATE/last-run.txt; dispatch outcome unchanged" >&2
  fi
fi
record_review_verdict
run_scripted_commit
# Per-run outcomes (S2, ALL lanes): capture HEAD HERE (pre-restore var,
# after any scripted commit so a build row binds the committed head) and
# append the row at the FINAL exit points below with the FINAL wrapper
# rc (post-integrity, post-marker, after the scripted-commit mapping
# _scripted_exit 21/22/23/24, and after restore-failure mapping). The
# restore checkout below moves HEAD to the base branch, so the row must
# use this captured var. Consumed by dispatch-guard.sh --batch (smoke)
# fail-closed on rc/=0 rows only. Single printf append; header created on first use. Append
# failure warns only (rc preserved) — consumers then simply find no row.
_dispatch_head="$(git -C "$REAL_DIR" rev-parse HEAD 2>/dev/null || true)"
_dispatch_outcomes_file="$STATE_ROOT/dispatch-outcomes.tsv"
restore_and_finish
finalize_run
