#!/usr/bin/env bash
# Pre-dispatch gate for orchestrator dispatches. Fail-closed: any unknown
# state fails before any executor starts. Zero-worktree rule (ADR-009):
# executors run in the repo main checkout (or the platform root for brain
# tickets), never in a persistent worktree.
# Usage:
#   dispatch-guard.sh --lane <lane> --ticket <short> --task-class <class>
#     [--dir <main-dir>] [--remote --repo <owner/repo> --model <lane-model>]
#     [--architect-reason <text> | --flagship-reason <text>] [--batch]
#     [--agent <a>] [--owner-confirmation <reference>]
# Rules enforced (see ROUTING.md lane resolution):
#   * lane file must exist in <root>/opencode/models/<lane>.json
#   * model/agent are lane-derived: --agent always rejected; --model rejected
#     locally, required remotely and must equal the lane file .model
#   * task-class allowlist + flagship reason on resolved flagship model
#   * review protocol both directions (review lane <-> review class)
#   * remote review forbidden: review/planning/decisions stay local (remote allows build plus read-only audits/architect)
#   * remote needs --repo + --model, forbids --dir (remote has no local dir)
#   * local --dir must be a repo main checkout (scripts/workspace.conf) or
#     the platform root for brain tickets, and the tree must be clean
#   * smoke then batch: --batch requires a prior successful smoke outcome
#     row (rc=0, <24h) for the ticket in
#     ${OPENCODE_EXEC_STATE:-<root>/.opencode-exec}/dispatch-outcomes.tsv
#     (S2; legacy dispatch-log-only smoke rows no longer unlock --batch)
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
# shellcheck source=dispatch-rules.sh
. "$SCRIPT_DIR/dispatch-rules.sh"
# shellcheck source=ledger-lib.sh
. "$SCRIPT_DIR/ledger-lib.sh"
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
usage: $(basename "$0") --lane <lane> --ticket <short> --task-class <class> [--dir <main-dir>] [--remote --repo <owner/repo> --model <lane-model>] [--architect-reason <text>|--flagship-reason <text>] [--batch] [--preflight] [--allow-large-diff] [--owner-confirmation <reference>]
  --owner-confirmation <reference> verified GitHub reference for a HIGH-risk brief (scripts/check-brief-risk.sh): https://github.com/<owner>/<repo>/issues/<n>#issuecomment-<id> (or .../pull/<n>#...) or <owner>/<repo>#<n>; this guard checks the shape offline only (no network call, existence unverified), the executors verify it exists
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
# --owner-confirmation shape check only (offline, no network call here):
# a supplied value must match one verified-reference format; existence is
# verified by the executors (scripts/owner-confirm.sh), never here. The
# HIGH-risk brief gate itself is enforced by the executors, never here.
if [ "$OWNER_CONFIRMATION_SET" = "1" ]; then
  if [ -z "${OWNER_CONFIRMATION//[[:space:]]/}" ]; then
    fail "--owner-confirmation needs a non-empty value"
  fi
  if ! [[ "$OWNER_CONFIRMATION" =~ ^(https://github\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/(issues|pull)/[1-9][0-9]*#issuecomment-[1-9][0-9]*|[A-Za-z0-9._-]+/[A-Za-z0-9._-]+#[1-9][0-9]*)$ ]]; then
    fail "--owner-confirmation must be a verified GitHub reference: https://github.com/<owner>/<repo>/issues/<n>#issuecomment-<id> (or .../pull/<n>#issuecomment-<id>) or <owner>/<repo>#<n>; free text refused (got: $OWNER_CONFIRMATION)"
  fi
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
dr_model_shape_ok "dispatch-guard: FAIL:" guard "$LANE" "$MODEL" || exit 64
dr_agent_ok "dispatch-guard: FAIL:" guard "$LANE" "$AGENT" || exit 64
CUSTOM_PROVIDERS="${ALLOWED_PROVIDERS:-$(custom_providers "$ROOT")}"
dr_model_provider_ok "dispatch-guard: FAIL:" guard "$MODEL" "$CUSTOM_PROVIDERS" || exit 64

# Remote transport passes the exact lane-file model; local never passes --model.
# Missing or mismatched remote --model is a policy violation (exit 64).
if [ "$REMOTE" = "1" ]; then
  [ -n "$MODEL_OVERRIDE" ] || fail "remote dispatch needs --model $MODEL (lane=$LANE): remote transport passes the exact lane-file .model"
  [ "$MODEL_OVERRIDE" = "$MODEL" ] || fail "refusing --model mismatch ($MODEL_OVERRIDE != $MODEL): remote --model must equal opencode/models/$LANE.json .model"
fi

# Task-class/lane pairing + flagship guard come from dispatch-rules.sh;
# call order preserves this guard's historical check sequence.
dr_task_class_ok "dispatch-guard: FAIL:" "$TASK_CLASS" || exit 64
dr_review_lane_ok "dispatch-guard: FAIL:" guard "$LANE" "$TASK_CLASS" || exit 64
dr_review_class_ok "dispatch-guard: FAIL:" "$LANE" "$TASK_CLASS" || exit 64
dr_designer_tester_ok "dispatch-guard: FAIL:" "$LANE" "$TASK_CLASS" || exit 64
dr_reason_cntrl_ok "dispatch-guard: FAIL:" "$ARCHITECT_REASON" || exit 64
NEEDS_REASON="$(dr_needs_reason "$LANE" "$MODEL")"
dr_flagship_class_ok "dispatch-guard: FAIL:" "$NEEDS_REASON" "$TASK_CLASS" || exit 64
dr_reason_presence_ok "dispatch-guard: FAIL:" guard "$NEEDS_REASON" "$ARCHITECT_REASON" "$LANE" "$MODEL" || exit 64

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
  # checks stay strict. Fail closed (E1): a failed git status is never
  # treated as a clean tree; the exemption applies only to successful
  # porcelain output.
  _dirty_rc=0
  _dirty_tree="$(git -C "$REAL_DIR" status --porcelain 2>/dev/null)" || _dirty_rc=$?
  [ "$_dirty_rc" -eq 0 ] \
    || fail "git status failed (exit $_dirty_rc) in $REAL_DIR; refusing to treat tree as clean"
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

# Smoke then batch: --batch requires a recent (within 24h) SUCCESSFUL
# smoke outcome row for the ticket in dispatch-outcomes.tsv (S2 —
# written post-run by opencode-exec.sh for every lane; columns
# ts_epoch ts_iso ticket lane repo rc head_sha), bound to the target
# repo when the outcome row carries a repo (col 5). Legacy
# dispatch-log-only smoke rows no longer unlock --batch (fail-closed;
# pre-S2 smoke runs must rerun smoke). An outcome row with an empty repo
# admits by ticket+recency only (analogous to the old legacy log rule).
if [ "$BATCH" = "1" ]; then
  case "$LANE" in
    smoke) fail "refusing --batch on smoke lane: smoke runs alone first, then batch" ;;
  esac
  OUTCOMES_FILE="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}/dispatch-outcomes.tsv"
  if [ ! -f "$OUTCOMES_FILE" ]; then
    fail "refusing --batch: no recent (24h) smoke row with successful outcome for ticket $TICKET in $OUTCOMES_FILE; rerun smoke first (lane=smoke ticket=$TICKET)"
  fi
  _smoke_repo=""
  if [ "$REMOTE" = "1" ]; then
    # Smoke runs are local-only and stamp the outcome repo (col 5) with
    # the workspace-relative main dir. Resolve owner/repo to that dir
    # slug via workspace.conf (dir|url rows; url ends /owner/repo[.git]).
    # Unresolvable remote-only repos resolve to empty and admit only
    # unstamped outcome rows.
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
  # Binding: an outcome row stamped with a repo (col 5) must match the
  # resolved repo slug; rows with an empty repo admit by ticket+recency.
  # An UNRESOLVED remote repo (repo="") therefore admits only unstamped
  # rows — never another repo's stamped smoke row (fail closed, #18).
  # Only rc=0 rows count: a failed smoke (rc!=0 outcome) never unlocks.
  if ! awk -F'\t' -v t="$TICKET" -v min="$_smoke_min" -v repo="$_smoke_repo" '
    $4 == "smoke" && $3 == t && $6 == "0" && ($1+0) >= min && (NF < 5 || $5 == "" || $5 == repo) { found=1 }
    END { exit(found ? 0 : 1) }' "$OUTCOMES_FILE"; then
    fail "refusing --batch: no recent (24h) smoke row with successful outcome for ticket $TICKET repo $_smoke_repo in $OUTCOMES_FILE; rerun smoke first for this repo"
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

# Quota snapshot enforcement (audit-p0 M1b): read-only parse of the cached
# snapshot only; this guard never fetches quota itself. Fresh + at/above
# crit: only nvidia/* lanes pass. Fresh + warn..crit-1: flagship fails,
# standard warns. Stale/missing/malformed: flagship fails closed, standard
# warns. Refusals append one row to quota-switch.tsv beside the snapshot.
# Pairing (M1c): quota refusals below exit 64 via fail() with a line
# starting 'dispatch-guard: FAIL: quota ' — queue-pump.sh parks (not
# blocks) tickets whose guard re-run emits that line; keep the prefix stable.
QUOTA_WARN_PCT="${QUOTA_WARN:-80}"
QUOTA_CRIT_PCT="${QUOTA_CRIT:-95}"
QUOTA_MAX_AGE_SEC="${QUOTA_SNAPSHOT_MAX_AGE_SEC:-3600}"
case "$QUOTA_WARN_PCT" in ''|*[!0-9]*) QUOTA_WARN_PCT=80 ;; esac
case "$QUOTA_CRIT_PCT" in ''|*[!0-9]*) QUOTA_CRIT_PCT=95 ;; esac
case "$QUOTA_MAX_AGE_SEC" in ''|*[!0-9]*) QUOTA_MAX_AGE_SEC=3600 ;; esac
QUOTA_SNAPSHOT_PATH="${QUOTA_SNAPSHOT_FILE:-${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}/quota-snapshot.tsv}"
QUOTA_SWITCH_PATH="$(dirname -- "$QUOTA_SNAPSHOT_PATH")/quota-switch.tsv"

quota_switch_log() {
  local _reason="$1" _max="$2" _now _iso
  _now="$(date -u +%s)"
  _iso="$(date -u -d "@$_now" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)"
  local _hdr=0
  [ -f "$QUOTA_SWITCH_PATH" ] || _hdr=1
  # Append via || (not if ! { ...; }): a brace-group redirection failure
  # bypasses the if-branch and leaks a raw 'Permission denied', while the
  # || arm always lands the WARN line. stderr is silenced BEFORE the >>
  # redirection (left-to-right), so the redirection error cannot leak.
  # The caller's fail() exit 64 follows either way.
  {
    if [ "$_hdr" = "1" ]; then printf 'ts_epoch\tts_iso\tticket\tlane\tmodel\tmax_percent\treason\n'; fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$_now" "$_iso" "$TICKET" "$LANE" "$MODEL" "$_max" "$_reason"
  } 2>/dev/null >>"$QUOTA_SWITCH_PATH" || echo "dispatch-guard: WARN: quota: cannot append switch log: $QUOTA_SWITCH_PATH" >&2
}

_quota_stale=1
_quota_max=""
_quota_ts=""
if [ -r "$QUOTA_SNAPSHOT_PATH" ]; then
  _quota_parsed="$(awk -F'\t' '
    /^#/ { next }
    $1 == "ts_epoch" { next }
    NF >= 4 {
      if (ts == "" && $1 ~ /^[0-9]+$/) ts = $1
      if ($4 ~ /^[0-9]+(\.[0-9]+)?$/) { v = int($4); if (max == "" || v > max) max = v }
    }
    END { if (ts != "" || max != "") printf "%s %s\n", ts, max }
  ' "$QUOTA_SNAPSHOT_PATH" 2>/dev/null || true)"
  { read -r _quota_ts _quota_max <<<"$_quota_parsed" || true; }
  if [ -n "$_quota_ts" ] && [ -n "$_quota_max" ]; then
    case "$_quota_ts" in
      *[!0-9]*|'') ;;
      *)
        _quota_age=$(( $(date +%s) - _quota_ts ))
        if [ "$_quota_age" -le "$QUOTA_MAX_AGE_SEC" ]; then
          _quota_stale=0
        fi
        ;;
    esac
  fi
fi
case "$LANE" in
  *-fallback) _quota_fb="$LANE" ;;
  *) _quota_fb="$LANE-fallback" ;;
esac
_quota_prov="$(printf '%s' "${MODEL%%/*}" | tr '[:upper:]' '[:lower:]')"

if [ "$_quota_stale" = "1" ]; then
  if [ "$NEEDS_REASON" = "1" ]; then
    quota_switch_log "stale-flagship" "${_quota_max:--}"
    fail "quota snapshot stale/missing; refresh: scripts/quota-meter.sh --snapshot $QUOTA_SNAPSHOT_PATH (ticket=$TICKET lane=$LANE model=$MODEL)"
  fi
  echo "dispatch-guard: WARN: quota snapshot stale/missing; refresh: scripts/quota-meter.sh --snapshot $QUOTA_SNAPSHOT_PATH (ticket=$TICKET lane=$LANE model=$MODEL)" >&2
elif [ "$_quota_max" -ge "$QUOTA_CRIT_PCT" ]; then
  if [ "$_quota_prov" != "nvidia" ]; then
    quota_switch_log "crit" "$_quota_max"
    fail "quota max=${_quota_max}% >= crit ${QUOTA_CRIT_PCT}% (ticket=$TICKET lane=$LANE model=$MODEL): demote to $_quota_fb (nvidia) or queue"
  fi
  echo "dispatch-guard: quota: max=${_quota_max}% >= crit ${QUOTA_CRIT_PCT}% but nvidia lane $LANE (model=$MODEL) allowed (ticket=$TICKET)" >&2
elif [ "$_quota_max" -ge "$QUOTA_WARN_PCT" ]; then
  if [ "$NEEDS_REASON" = "1" ]; then
    quota_switch_log "warn-flagship" "$_quota_max"
    fail "quota max=${_quota_max}% >= warn ${QUOTA_WARN_PCT}% on flagship lane (ticket=$TICKET lane=$LANE model=$MODEL): demote to $_quota_fb (nvidia) or queue"
  fi
  echo "dispatch-guard: WARN: quota max=${_quota_max}% >= warn ${QUOTA_WARN_PCT}% (ticket=$TICKET lane=$LANE model=$MODEL)" >&2
fi

# Token-scope snapshot enforcement (audit-p0 G4, IDEA-058): read-only parse
# of the cached verdict snapshot only — this guard never calls the network
# or the scope-writer script. Fresh FAIL hard-fails every lane; stale,
# missing, malformed or WARN verdicts warn only and every lane passes.
# No switch-log write for token-scope refusals. Pairing (G4, extends M1c):
# fresh-FAIL refusals exit 64 via fail() with a line starting
# 'dispatch-guard: FAIL: token-scope ' — queue-pump.sh parks tickets whose
# guard re-run emits that line; keep the prefix stable.
TOKEN_SCOPE_MAX_AGE_SEC="${TOKEN_SCOPE_MAX_AGE_SEC:-86400}"
case "$TOKEN_SCOPE_MAX_AGE_SEC" in ''|*[!0-9]*) TOKEN_SCOPE_MAX_AGE_SEC=86400 ;; esac
TOKEN_SCOPE_PATH="${TOKEN_SCOPE_SNAPSHOT_FILE:-${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}/token-scope.tsv}"
_token_ts=""
_token_verdict=""
_token_kind=""
_token_bad=""
if [ -r "$TOKEN_SCOPE_PATH" ]; then
  _token_parsed="$(awk -F'\t' '
    /^#/ { next }
    $1 == "ts_epoch" { next }
    NF >= 4 && $1 ~ /^[0-9]+$/ && ($2 == "PASS" || $2 == "WARN" || $2 == "FAIL") {
      printf "%s %s %s %s\n", $1, $2, $3, $4; exit
    }
  ' "$TOKEN_SCOPE_PATH" 2>/dev/null || true)"
  { read -r _token_ts _token_verdict _token_kind _token_bad <<<"$_token_parsed" || true; }
fi
_token_fresh=0
if [ -n "$_token_ts" ]; then
  case "$_token_ts" in
    *[!0-9]*|'') ;;
    *)
      _token_age=$(( $(date +%s) - _token_ts ))
      if [ "$_token_age" -le "$TOKEN_SCOPE_MAX_AGE_SEC" ]; then
        _token_fresh=1
      fi
      ;;
  esac
fi
if [ "$_token_fresh" = "0" ]; then
  echo "dispatch-guard: WARN: token-scope snapshot stale/missing/malformed; refresh: scripts/doctor.sh --network (ticket=$TICKET lane=$LANE model=$MODEL)" >&2
elif [ "$_token_verdict" = "FAIL" ]; then
  fail "token-scope verdict=FAIL kind=${_token_kind:-unknown} bad_scopes=${_token_bad:--}; refresh: scripts/doctor.sh --network (ticket=$TICKET lane=$LANE model=$MODEL)"
elif [ "$_token_verdict" = "WARN" ]; then
  echo "dispatch-guard: WARN: token-scope verdict=WARN kind=${_token_kind:-unknown} bad_scopes=${_token_bad:--}; refresh: scripts/doctor.sh --network (ticket=$TICKET lane=$LANE model=$MODEL)" >&2
fi

if [ "$REMOTE" = "1" ]; then
  echo "dispatch-guard: PASS: lane=$LANE agent=$AGENT model=$MODEL ticket=$TICKET task_class=$TASK_CLASS mode=remote repo=$REPO batch=$BATCH"
else
  echo "dispatch-guard: PASS: lane=$LANE agent=$AGENT model=$MODEL ticket=$TICKET task_class=$TASK_CLASS mode=local dir=$DIR batch=$BATCH"
fi
