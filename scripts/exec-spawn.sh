#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154 # cross-file globals by design; PLAN_PRE_DIGEST/SESSION_CREATED/spawn_rc assigned here, read in entry

# exec-spawn.sh - run-state setup + spawn helpers extracted from
# opencode-exec.sh (seam-splits S4). Function bodies verbatim from entry
# (S1 phase functions move whole, incl header comment + return 0).
# Sourced only by opencode-exec.sh: function definitions, no exec side effects.
#
# Globals contract:
#   Read: ROOT, STATE_ROOT, STATE, MODEL_STATE, ROLE_DIR, ROLE_SESSION_ID,
#     EFFECTIVE_SESSION_ID, SESSION_ID, ROLE, REAL_DIR, AUTH_FILE, BRANCH,
#     BASE, TASK_CLASS, ARCHITECT_REASON, LANE, MODEL, VARIANT, TITLE, AUTO,
#     AGENT, TICKET, REPO_LOG, TRUST_BLOCK, OPENCODE_BIN,
#     WORKSPACE_SLUG, EXEC_TIMEOUT_SEC (entry init, default 3600, 0=off).
#     REPO_LOCK_FD inherited at call time.
#   Written: TASK (setup_run_state assembly rewrites it), RUNTIME_FACTS,
#     MODEL_STATE, ROLE, ROLE_DIR, ROLE_SESSION_ID,
#     EFFECTIVE_SESSION_ID, LOG_FILE, TS_EPOCH, TS_ISO, TITLE, REASON_LOG,
#     args (array), REVIEW_CAPTURE_FILE, SESSION_CREATED, PLAN_PRE_DIGEST,
#     PLAN_PRE_OK, rc, spawn_rc, _review_bound_head; exported XDG_DATA_HOME, XDG_STATE_HOME,
#     XDG_CACHE_HOME, OPENCODE_DISABLE_AUTOUPDATE, OPENCODE_LANE,
#     OPENCODE_ROLE, OPENCODE_AGENT, OPENCODE_MODEL, OPENCODE_VARIANT,
#     OPENCODE_TICKET, OPENCODE_ORCHESTRATOR_MODEL,
#     OPENCODE_ORCHESTRATOR_VARIANT.
#   FDs touched: REPO_LOCK_FD inherited at call time and closed in spawn
#     children via {REPO_LOCK_FD}>&- redirections (wrapper keeps its own);
#     ledger lock via ledger_lock_acquire/release (dispatch-log append in
#     setup_run_state); trap state: spawn_executor clears the EXIT trap
#     (trap - EXIT) after the consume point, verbatim position.
#   External commands: git (snapshot git via plan_snapshot_digest),
#     timeout (GNU coreutils spawn wrap, when EXEC_TIMEOUT_SEC enabled),
#     mkdir, chmod, ln, date, printf, tee (capture pipelines), env, git
#     (C5 review checkout/diff injection); entry helpers die,
#     dr_routing_orchestrator_model / dr_routing_orchestrator_variant
#     (dispatch-rules.sh); sourced fns build_runtime_facts (exec-facts.sh),
#     secret_redact_all (entry), queue_slug (queue-lib.sh),
#     plan_snapshot_digest (exec-sync.sh), ledger_lock_acquire /
#     ledger_lock_release / ledger_rotate_if_needed / ledger_index_upsert /
#     ledger_close_lock_fds (ledger-lib.sh).
#     sha256sum/awk/sort/find/mktemp/rm/readlink run inside
#     plan_snapshot_digest (exec-sync.sh), not directly here.

# setup_run_state: task assembly + run state + dispatch log row (globals: TASK STATE MODEL_STATE ROLE_DIR EFFECTIVE_SESSION_ID LOG_FILE)
setup_run_state() {
# Brief backstop: the wrapper already synced. The footer is agent-aware:
# build executors leave changes UNCOMMITTED (the wrapper stages/scans/
# commits/pushes post-session via scripted-commit.sh, audit-p0 G7);
# read-only plan agents must not touch the tree. The wrapper restores
# the base branch afterwards in both cases.
RUNTIME_FACTS="$(build_runtime_facts || true)"
# Defense in depth (audit-p0 A4 review): redact the whole facts block
# before it enters the brief, not only on the last-run append path below.
# A redaction failure dies 64 like every secret_redact_all call site (the
# EXIT trap armed at branch-attach restores the start branch).
RUNTIME_FACTS="$(printf '%s\n' "$RUNTIME_FACTS" | secret_redact_all)"
if [ "$AGENT" = "plan" ]; then
  TASK="$TRUST_BLOCK"$'\n'"[opencode-exec sync: origin fetched; clean tree; on branch $BRANCH (base $BASE).] $RUNTIME_FACTS $TASK [End: read-only plan agent — do not edit, commit, or run git commands; wrapper restores base branch.]"
elif [ "$REAL_DIR" = "$(cd "$ROOT" && pwd -P)" ]; then
  TASK="$TRUST_BLOCK"$'\n'"[opencode-exec sync: origin fetched; clean tree; on branch $BRANCH (base $BASE).] $RUNTIME_FACTS $TASK [End: leave changes UNCOMMITTED — do not stage, commit, or push; the wrapper stages, credential-scans, commits, and pushes post-session on $BRANCH; if package.json or package-lock.json differ from $BASE, run npm ci before tests; the wrapper restores the checkout to $BASE afterwards; do not stage or commit ATTENTION.md or RISK-LOG.md unless explicitly requested by the task.]"
else
  TASK="$TRUST_BLOCK"$'\n'"[opencode-exec sync: origin fetched; clean tree; on branch $BRANCH (base $BASE).] $RUNTIME_FACTS $TASK [End: leave changes UNCOMMITTED — do not stage, commit, or push; the wrapper stages, credential-scans, commits, and pushes post-session on $BRANCH; if package.json or package-lock.json differ from $BASE, run npm ci before tests; the wrapper restores the checkout to $BASE afterwards.]"
fi

# (Secret scan, risk gate, preflight, and auth check ran pre-attach above.)
# REPO_LOG + STATE were derived before the gh block above (single source);
# the log row below and the persistent session dir/id (R3) reuse REPO_LOG.
mkdir -p "$STATE"
# C5 (step 8a): review lanes judge the wrapper-injected diff on the ticket
# tree. Enforce ticket-branch checkout, record the bound head at dispatch,
# and inject recorded-base..head diff (cap 61440 bytes; truncated -> marker
# + complete file list). Plan-lane read-only config unchanged.
if [ "$LANE" = "review" ] || [ "$LANE" = "review-fallback" ]; then
  _rb_cur="$(git -C "$REAL_DIR" branch --show-current 2>/dev/null || true)"
  if [ "$_rb_cur" != "$BRANCH" ] && git -C "$REAL_DIR" rev-parse --verify --quiet "refs/heads/$BRANCH^{commit}" >/dev/null 2>&1; then
    git -C "$REAL_DIR" checkout -q "$BRANCH" || die "review dispatch: cannot check out ticket branch $BRANCH in $REAL_DIR for $TICKET"
  fi
  _review_bound_head="$(git -C "$REAL_DIR" rev-parse HEAD 2>/dev/null || true)"
  [ -n "$_review_bound_head" ] || die "review dispatch: cannot record bound head for $TICKET in $REAL_DIR"
  { printf '%s\n' "$_review_bound_head" >"$STATE/review-bound-head" && chmod 600 "$STATE/review-bound-head"; } \
    || die "review dispatch: cannot write bound head to $STATE/review-bound-head for $TICKET; refusing spawn (C5 binding is fail-closed)"
  _rb_base="$(git -C "$REAL_DIR" config --get "branch.$BRANCH.opencodeBase" 2>/dev/null || true)"; [ -n "$_rb_base" ] || _rb_base="$BASE"
  _rb_ref=""; if git -C "$REAL_DIR" rev-parse --verify -q "origin/${_rb_base}^{commit}" >/dev/null 2>&1; then _rb_ref="origin/$_rb_base"; elif git -C "$REAL_DIR" rev-parse --verify -q "${_rb_base}^{commit}" >/dev/null 2>&1; then _rb_ref="$_rb_base"; fi
  _rb_mb=""; [ -n "$_rb_ref" ] && _rb_mb="$(git -C "$REAL_DIR" merge-base "$_rb_ref" "$_review_bound_head" 2>/dev/null || true)"
  _rb_tmp="$(mktemp "$STATE/.review-diff.XXXXXX" 2>/dev/null || true)"
  if [ -n "$_rb_mb" ] && [ -n "$_rb_tmp" ] && git -C "$REAL_DIR" diff "$_rb_mb" "$_review_bound_head" >"$_rb_tmp" 2>/dev/null; then
    _rb_size="$(wc -c <"$_rb_tmp")"; _rb_size="${_rb_size//[[:space:]]/}"
    if [ "$_rb_size" -gt 61440 ]; then
      _rb_files="$(git -C "$REAL_DIR" diff --name-only "$_rb_mb" "$_review_bound_head" 2>/dev/null || true)"
      _rb_diff="$(head -c 61440 "$_rb_tmp" 2>/dev/null || true)"
      TASK="$TASK"$'\n\n'"[SABO REVIEW DIFF bound_head=$_review_bound_head base=$_rb_base truncated=1 cap_bytes=61440]"$'\n'"$_rb_diff"$'\n'"[SABO_DIFF_TRUNCATED diff exceeded 61440 bytes; complete file list follows:]"$'\n'"$_rb_files"
    else
      _rb_diff="$(cat "$_rb_tmp" 2>/dev/null || true)"
      TASK="$TASK"$'\n\n'"[SABO REVIEW DIFF bound_head=$_review_bound_head base=$_rb_base]"$'\n'"$_rb_diff"
    fi
  else
    TASK="$TASK"$'\n\n'"[SABO REVIEW DIFF bound_head=$_review_bound_head base=$_rb_base unavailable: cannot compute recorded-base diff]"
  fi
  [ -z "$_rb_tmp" ] || rm -f "$_rb_tmp"
fi
# MODEL_STATE split (R3, ADR-015 as amended v1 step 4; P2-2 carve-out
# below): smoke keeps the ephemeral per-run XDG trio; every other lane
# uses the persistent per-(repo x role x ticket) dir (role = lane minus
# -fallback suffix; repair/retry of the same ticket reuses it) EXCEPT review lanes,
# which are ephemeral per-run since sonnet-audit-2 P2-2 (C2 acceptance:
# two review tickets/commits never share a session). AUTH_FILE was
# resolved at the top, before this XDG override — only the trio
# target changes.
if [ "$LANE" = "smoke" ]; then
  MODEL_STATE="$STATE"
elif [ "$LANE" = "review" ] || [ "$LANE" = "review-fallback" ]; then
  # Ephemeral review session (P2-2): fresh dir + fresh session id per
  # dispatch (epoch+pid suffix; ticket is kebab-validated in the entry
  # before spawn, so the id stays charset-safe). No persistent role
  # dir, no session-created marker read/write for review lanes.
  _eph_epoch="$(date +%s 2>/dev/null || printf '0')"
  case "$_eph_epoch" in ''|*[!0-9]*) _eph_epoch=0 ;; esac
  ROLE=""
  ROLE_DIR=""
  ROLE_SESSION_ID="ses_$(queue_slug "$REPO_LOG")_review_${TICKET}_${_eph_epoch}$$"
  MODEL_STATE="$STATE_ROOT/review-sessions/$(queue_slug "$REPO_LOG")__${TICKET}-${_eph_epoch}-$$"
else
  ROLE="${LANE%-fallback}"
  ROLE_DIR="$STATE_ROOT/sessions/$(queue_slug "$REPO_LOG")__${ROLE}__${TICKET}"
  ROLE_SESSION_ID="ses_$(queue_slug "$REPO_LOG")_${ROLE}_${TICKET}"
  MODEL_STATE="$ROLE_DIR"
fi
# Effective session id (single source for the last-run header, the spawn
# --session arg, and the post-run NOTE): explicit --session-id wins, else
# the generated id (per-(repo x role x ticket) persistent, or the unique
# ephemeral review id above); empty only for smoke without an explicit
# id (header records '-', spawn uses --title).
if [ -n "$SESSION_ID" ]; then
  EFFECTIVE_SESSION_ID="$SESSION_ID"
elif [ "$LANE" != "smoke" ]; then
  EFFECTIVE_SESSION_ID="$ROLE_SESSION_ID"
fi
# PF2a run tag: unique per dispatch; spawn children inherit it (ambient, or
# via ambient export) so finalize can kill
# tagged background orphans by /proc environ scan (exec-outcome.sh).
SABO_RUN_ID="${TICKET}-$(date +%s 2>/dev/null || printf '0')-$$"; export SABO_RUN_ID
mkdir -p "$MODEL_STATE/data/opencode" "$MODEL_STATE/state" "$MODEL_STATE/cache"
# 0700 session storage at rest (audit-p0 A1): tighten the per-run dir,
# the model-state dir (role dir, or per-run dir for smoke), and the
# data/state/cache trio (XDG_* below; data/ holds the opencode session
# DB) on every dispatch — idempotent for existing dirs created loose by
# older runs. (gh dir above is already chmod 700.)
chmod 700 "$STATE" "$MODEL_STATE" "$MODEL_STATE/data" "$MODEL_STATE/state" "$MODEL_STATE/cache"
# GC last-use (v1-s4 fix): refresh top-dir mtime every dispatch (mkdir/chmod
# do not), so GC's 7d age is last-use, not creation; ROLE_DIR when distinct.
touch "$MODEL_STATE" 2>/dev/null || true
if [ -n "${ROLE_DIR:-}" ] && [ "$ROLE_DIR" != "$MODEL_STATE" ]; then touch "$ROLE_DIR" 2>/dev/null || true; fi
ln -sfn "$AUTH_FILE" "$MODEL_STATE/data/opencode/auth.json"
# Session-creation marker (R3; skipped entirely for review lanes,
# P2-2 ephemeral: no persistent role dir to mark): read pre-spawn, written post-spawn
# only on the generated-id path (SESSION_ID empty) and only when the
# raw spawn exits rc==0 (write site below, before the NOTE append), so a
# failed spawn never leaves a false marker claiming this run created
# the session, and an explicit --session-id run never touches it (else
# the next generated run would falsely say 'continued'). The post-run
# last-run NOTE reads created vs continued from SESSION_CREATED
# (derived pre-spawn from marker existence); a marker write failure
# warns only, outcome unchanged, and the note still treats the run as
# created.
export XDG_DATA_HOME="$MODEL_STATE/data"
export XDG_STATE_HOME="$MODEL_STATE/state"
export XDG_CACHE_HOME="$MODEL_STATE/cache"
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
# Orchestrator slug/variant from routing.json (single home; dispatch-rules.sh
# getters return empty on missing/malformed config — no built-in fallback
# defaults; check-model-routing.sh fails closed on bad config).
OPENCODE_ORCHESTRATOR_MODEL="$(dr_routing_orchestrator_model)"
export OPENCODE_ORCHESTRATOR_MODEL
OPENCODE_ORCHESTRATOR_VARIANT="$(dr_routing_orchestrator_variant)"
export OPENCODE_ORCHESTRATOR_VARIANT

printf 'lane=%s agent=%s model=%s variant=%s dir=%s ticket=%s session=%s task_class=%s architect_reason=%s\n' \
  "$LANE" "$AGENT" "$MODEL" "${VARIANT:--}" "$REAL_DIR" "$TICKET" "${EFFECTIVE_SESSION_ID:--}" "$TASK_CLASS" "${ARCHITECT_REASON:--}" \
  | secret_redact_all >"$STATE/last-run.txt"

LOG_FILE="$STATE_ROOT/dispatch-log.tsv"
# Ledger rotation + ticket index (audit-p0 B8, ledger-lib.sh): append
# under the dispatch-log flock; rotate by size BEFORE appending (die
# loud on rotation failure, never append to an oversized ledger);
# index the row best-effort after append (index never gates evidence).
ledger_lock_acquire "$LOG_FILE" || die "cannot lock dispatch ledger $LOG_FILE; refusing dispatch"
if [ ! -f "$LOG_FILE" ]; then
  printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\trepo\tdir\trisk\n' >"$LOG_FILE"
fi
ledger_rotate_if_needed "$LOG_FILE" $'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\trepo\tdir\trisk' \
  || die "dispatch ledger rotation failed for $LOG_FILE; refusing to append to oversized unrotated ledger"
TS_EPOCH="$(ledger_close_lock_fds; date +%s)"
TS_ISO="$(ledger_close_lock_fds; date -u +%FT%TZ)"
REASON_LOG="${ARCHITECT_REASON//$'\t'/ }"
# Optional trailing columns (10/11/12): repo slug + main dir + risk
# (always 'none' since step 8a deleted the brief lint). Readers tolerate these;
# dispatch-guard --batch binds its smoke row to col 10 when present
# (legacy 9-col rows: ticket+recency only).
# (REPO_LOG derived before state setup above; reused here, not re-derived.)
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
  "$TS_EPOCH" "$TS_ISO" "$LANE" "$AGENT" "$MODEL" "${VARIANT:--}" "$TICKET" "$TASK_CLASS" "$REASON_LOG" "$REPO_LOG" "$REAL_DIR" "none" \
  | ( ledger_close_lock_fds; secret_redact_all ) >>"$LOG_FILE"
ledger_index_upsert "$LOG_FILE" "$TICKET" "$LANE" "$TS_EPOCH" local
ledger_lock_release
return 0
}

# build_spawn_args: spawn argv assembly (globals: args TASK)
build_spawn_args() {
if [ -n "$VARIANT" ]; then
  args=(run --standalone --agent "$AGENT" -m "${MODEL}#${VARIANT}")
else
  args=(run --standalone --agent "$AGENT" -m "$MODEL")
fi
[ "$AUTO" = "1" ] && args+=(--auto)
if [ -n "$EFFECTIVE_SESSION_ID" ]; then
  # Explicit --session-id wins over the generated role session (R3); the
  # effective id is the single source computed at state setup.
  args+=(--session "$EFFECTIVE_SESSION_ID")
else
  # Smoke only (validated above): ephemeral per-run session via --title.
  args+=(--title "$TITLE")
fi
args+=("$TASK")
return 0
}

# spawn_executor: snapshot/capture/spawn (globals: rc spawn_rc SESSION_CREATED)
spawn_executor() {
# Snapshot BEFORE `trap - EXIT` is cleared: a snapshot failure dies here
# (exit 64) while the pre-exec EXIT trap is still armed, so the trap
# restores the start/base branch and deletes a branch this run created --
# the executor is never spawned on an unverifiable tree.
PLAN_PRE_DIGEST=""; PLAN_PRE_OK=0
if [ "$AGENT" = "plan" ]; then
  if PLAN_PRE_DIGEST="$(plan_snapshot_digest "$REAL_DIR")"; then
    PLAN_PRE_OK=1
  fi
  if [ "$PLAN_PRE_OK" -ne 1 ]; then
    die "plan pre-run snapshot failed in $REAL_DIR; refusing to spawn plan executor on an unverifiable tree (branch restored by pre-exec trap)"
  fi
fi
# NOTE: the pre-exec EXIT trap is cleared after the snapshot below;
# snapshot failures die 64 pre-spawn and restore like other post-attach
# pre-exec failures.
# Token hygiene + permission injection: GH_TOKEN is stripped from the
# model child for ALL lanes (the wrapper process keeps its own GH_TOKEN
# for post-run gh/git); plan spawns only get OPENCODE_CONFIG_CONTENT
# denying shell/edit/grep via "*" plus explicit shell/edit/grep denies,
# allowing read/glob/skill/question/webfetch/websearch (review lanes deny
# webfetch/websearch instead, S7 below), with sensitive
# env reads denied after the read allow (nested read object preserves
# rule order; verified on opencode v2.6.7 `debug agents --standalone`:
# injected rules land last, last-match-wins, *.env.example re-allowed
# after the env denies). With read env-deny + shell deny + grep deny,
# env-file contents are unreachable to a plan model; the tradeoff is
# reviewers navigate by the brief's diff/file list + read/glob instead
# of grep. All spawns pass --standalone (private server per spawn, see
# args above) so this injected config and the stripped env actually
# reach the model process rather than a reused background service.
# Build spawns strip any inherited OPENCODE_CONFIG_CONTENT (no injection).
# S3: every opencode spawn closes REPO_LOCK_FD in the child via
# redirection (the wrapper keeps its own copy and holds the lock for the
# whole run; the model child must not inherit — and so cannot release or
# leak — the lock FD). Capture pipelines close it on the whole
# `( opencode | tee )` subshell, so tee cannot inherit it either
# (an orphaned tee must not wedge the lock).
rc=0
# Spawn timeout wrap (sonnet-audit S5/E1): EXEC_TIMEOUT_SEC (entry init,
# default 3600, 0 disables) wraps ONLY the model spawn in both arms via
# GNU timeout; rc124 flows the normal failure paths (no partial commit).
# Empty-array expansion is safe on bash >= 4.4.
local _spawn_timeout=()
if [ "${EXEC_TIMEOUT_SEC:-3600}" != "0" ]; then
  _spawn_timeout=(timeout --signal=TERM --kill-after=30s "${EXEC_TIMEOUT_SEC:-3600}s")
fi
# S2 capture (review lanes, local exec): tee stdout to the per-run capture file (0600) for machine verdict parsing; stderr goes to errtmp, replayed after the pipeline to spawn-output.err + inserted into review capture before the verdict block. pipefail preserves child rc.
# Every other lane tees stdout to spawn-output.txt; pump provider classification scans ONLY spawn-output.err.
REVIEW_CAPTURE_FILE=""
case "$LANE" in
  review|review-fallback) REVIEW_CAPTURE_FILE="$STATE/review-output.txt" ;;
esac
if [ -n "$REVIEW_CAPTURE_FILE" ]; then
  if ! { : >"$REVIEW_CAPTURE_FILE" && chmod 600 "$REVIEW_CAPTURE_FILE"; } 2>/dev/null; then
    echo "opencode-exec: WARN: cannot create/chmod 600 review capture file $REVIEW_CAPTURE_FILE; spawning without capture (verdict marker will classify as missing)" >&2
    REVIEW_CAPTURE_FILE=""
  fi
fi
SPAWN_CAPTURE_FILE="$STATE/spawn-output.txt"; SPAWN_ERR_FILE="$STATE/spawn-output.err"; _spawn_errtmp="$STATE/.spawn-stderr.$$" # stderr captured separately (v1s7): pump provider match scans ONLY .err
if ! { : >"$SPAWN_CAPTURE_FILE" && : >"$SPAWN_ERR_FILE" && chmod 600 "$SPAWN_CAPTURE_FILE" "$SPAWN_ERR_FILE"; } 2>/dev/null; then echo "opencode-exec: WARN: cannot create spawn capture $SPAWN_CAPTURE_FILE; spawning without it" >&2; SPAWN_CAPTURE_FILE=""; SPAWN_ERR_FILE=""; fi
# Session-creation marker (R3): generated-id path only (SESSION_ID
# empty); explicit --session-id runs never read/write it. Pre-spawn
# only READ the marker to derive SESSION_CREATED: a regular marker file
# means the role session was already created by an earlier generated
# run (continued); anything else is treated as created by this run.
# The marker WRITE happens post-spawn, only on raw spawn rc==0 (see
# below), so a spawn that fails leaves no marker and the next run still
# says created.
if [ "$LANE" != "smoke" ] && [ "$LANE" != "review" ] && [ "$LANE" != "review-fallback" ] && [ -z "$SESSION_ID" ]; then
  if [ -f "$ROLE_DIR/session-created" ]; then
    SESSION_CREATED=0
  else
    SESSION_CREATED=1
  fi
fi
trap - EXIT # exec is about to run; post-run restore below owns the outcome
# Plan-lane injected config (S7): review lanes deny web tools (untrusted
# diff input + egress); all other plan lanes keep web allows byte-identical.
_plan_cfg='{"agent":{"plan":{"permission":{"*":"deny","read":{"*":"allow","*.env":"deny","*.env.*":"deny","*.env.example":"allow"},"glob":"allow","grep":"deny","skill":"allow","question":"allow","webfetch":"allow","websearch":"allow","shell":"deny","edit":"deny"}}}}'
if [ "$LANE" = "review" ] || [ "$LANE" = "review-fallback" ]; then
  _plan_cfg='{"agent":{"plan":{"permission":{"*":"deny","read":{"*":"allow","*.env":"deny","*.env.*":"deny","*.env.example":"allow"},"glob":"allow","grep":"deny","skill":"allow","question":"allow","webfetch":"deny","websearch":"deny","shell":"deny","edit":"deny"}}}}'
fi
_cfg_env=(-u OPENCODE_CONFIG_CONTENT)
if [ "$AGENT" = "plan" ]; then
  if [ -n "$REVIEW_CAPTURE_FILE" ] && [ -n "$SPAWN_CAPTURE_FILE" ]; then
    ( OPENCODE_CONFIG_CONTENT="$_plan_cfg" \
      "${_spawn_timeout[@]}" env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" 2>"$_spawn_errtmp" | tee "$REVIEW_CAPTURE_FILE" | tee "$SPAWN_CAPTURE_FILE" ) {REPO_LOCK_FD}>&- || rc=$?
  elif [ -n "$REVIEW_CAPTURE_FILE" ]; then
    ( OPENCODE_CONFIG_CONTENT="$_plan_cfg" \
      "${_spawn_timeout[@]}" env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" 2>"$_spawn_errtmp" | tee "$REVIEW_CAPTURE_FILE" ) {REPO_LOCK_FD}>&- || rc=$?
  elif [ -n "$SPAWN_CAPTURE_FILE" ]; then
    ( OPENCODE_CONFIG_CONTENT="$_plan_cfg" \
      "${_spawn_timeout[@]}" env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" 2>"$_spawn_errtmp" | tee "$SPAWN_CAPTURE_FILE" ) {REPO_LOCK_FD}>&- || rc=$?
  else
    OPENCODE_CONFIG_CONTENT="$_plan_cfg" \
      "${_spawn_timeout[@]}" env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" {REPO_LOCK_FD}>&- || rc=$?
  fi
elif [ -n "$REVIEW_CAPTURE_FILE" ]; then
  ( env -u GH_TOKEN "${_cfg_env[@]}" "${_spawn_timeout[@]}" env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" 2>"$_spawn_errtmp" | tee "$REVIEW_CAPTURE_FILE" ) {REPO_LOCK_FD}>&- || rc=$?
elif [ -n "$SPAWN_CAPTURE_FILE" ]; then
  ( env -u GH_TOKEN "${_cfg_env[@]}" "${_spawn_timeout[@]}" env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" 2>"$_spawn_errtmp" | tee "$SPAWN_CAPTURE_FILE" ) {REPO_LOCK_FD}>&- || rc=$?
else
  env -u GH_TOKEN "${_cfg_env[@]}" "${_spawn_timeout[@]}" env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" {REPO_LOCK_FD}>&- || rc=$?
fi
if [ -f "$_spawn_errtmp" ]; then # replay stderr (deterministic tmp file, no procsub race); WARN-only, spawn rc preserved
  if [ -n "$SPAWN_ERR_FILE" ]; then cat "$_spawn_errtmp" | tee "$SPAWN_ERR_FILE" >&2 {REPO_LOCK_FD}>&- || echo "opencode-exec: WARN: spawn stderr replay failed; spawn rc preserved" >&2; else cat "$_spawn_errtmp" >&2 || echo "opencode-exec: WARN: spawn stderr replay failed; spawn rc preserved" >&2; fi
  if [ -n "$REVIEW_CAPTURE_FILE" ] && [ -s "$_spawn_errtmp" ]; then
    _sabo_n="$(awk '/^SABO_/ {print NR; exit}' "$REVIEW_CAPTURE_FILE" 2>/dev/null || true)"
    if [ -n "$_sabo_n" ]; then _sabo_tmp="$STATE/.review-reorder.$$"; head -n $((_sabo_n - 1)) "$REVIEW_CAPTURE_FILE" >"$_sabo_tmp" 2>/dev/null && cat "$_spawn_errtmp" >>"$_sabo_tmp" && tail -n +"$_sabo_n" "$REVIEW_CAPTURE_FILE" >>"$_sabo_tmp" && chmod 600 "$_sabo_tmp" && mv "$_sabo_tmp" "$REVIEW_CAPTURE_FILE" || { echo "opencode-exec: WARN: review stderr insert failed; spawn rc preserved" >&2; rm -f "$_sabo_tmp"; }; else cat "$_spawn_errtmp" >>"$REVIEW_CAPTURE_FILE" 2>/dev/null || echo "opencode-exec: WARN: review stderr append failed; spawn rc preserved" >&2; fi
  fi
  rm -f "$_spawn_errtmp"
fi
spawn_rc=$rc # raw spawn rc, before plan-integrity rewrite (gates session-created marker)
sabo_kill_run_orphans || true # PF2a primary: kill tagged leftovers NOW (before verify/commit/restore can be mutated); final sweep in write_dispatch_outcome stays as safety net
return 0
}
