#!/usr/bin/env bash
# shellcheck shell=bash
# pump-finalize.sh - per-ticket finalize step extracted from queue-pump.sh
# (seam-splits S5). run_one_finalize body verbatim except the critic
# block, extracted as critic_verdict() above it (verbatim block, called
# at the same point with the same globals; its return-2 becomes the
# caller's return 2). Sourced only by queue-pump.sh.
# Never call run_one_finalize in a subshell (PREP_* restore is caller-side).
#
# PREP_* contract: # Batch state (main-owned; run_one_prepare fills PREP_*, main snapshots
# them into B_* arrays per spawned ticket, run_one_finalize restores).
# run_one_finalize is read-only w.r.t. PREP_* (snapshots them into locals).
#
# Globals contract:
#   Read: PREP_REPO, PREP_TICKET, PREP_LANE, PREP_HAVE_DIR, PREP_TIP_BEFORE,
#     PREP_PIDFILE, PREP_JOB_ID, PREP_EXEC_PID, PREP_START_TS, QUEUE_BIN,
#     JOBS_BIN, ROOT; critic_verdict additionally reads caller locals lane,
#     have_dir, tip_before, ticket, repo, pidfile (dynamic scope).
#   Written: _marker_now, _critic_rc (globals); rc only otherwise
#     (0 done, 2 continue). Locals: run_one_finalize exec_code/repo/
#     ticket/lane/have_dir/tip_before/pidfile/JOB_ID/exec_pid/start_ts/
#     _cp/_cs/_cj/_cm; critic_verdict critic_agent/critic_dir/
#     critic_dirty/critic_reason/base_ref/base_name/evidence/merge_base/
#     critic_dirty_rc/critic_status_failed/_critic_head_ref/
#     _critic_cand/tip_after.
#   FDs touched: none.
#   External commands: bash "$QUEUE_BIN"/"$JOBS_BIN", git, jq (lane agent
#     lookup), cut, grep, rm, printf; sibling write_sidecar_marker
#     (pump-queue.sh).

critic_verdict() {
  # Post-run critics (editing lanes only): an exit-0 build must land a
  # commit, not just claim done. Plan lanes never edit, so they skip both.
  local critic_agent=""
  if [ -n "$lane" ] && [ -f "$ROOT/opencode/models/$lane.json" ]; then
    critic_agent="$(jq -r '.agent // "build"' "$ROOT/opencode/models/$lane.json" 2>/dev/null || true)"
  fi
  # Unreadable/missing lane file cannot prove a plan lane: fail closed
  # as editing (opencode-exec.sh defaults a missing .agent to build).
  if [ "$critic_agent" != "plan" ]; then
    local critic_dir="$have_dir" critic_dirty="" critic_reason=""
    local base_ref="" base_name="" evidence="" merge_base=""
    # E1 fail closed: a failed git status blocks with a named
    # git-status-failed reason (sentinel below), never reads as clean.
    # The platform-root exemption applies only to successful output.
    local critic_dirty_rc=0 critic_status_failed=0
    critic_dirty="$(git -C "$critic_dir" status --porcelain 2>/dev/null)" || critic_dirty_rc=$?
    if [ "$critic_dirty_rc" -ne 0 ]; then
      critic_status_failed=1
      critic_dirty="git-status-failed"
    elif [ "$critic_dir" = "$(cd "$ROOT" && pwd -P)" ]; then
      critic_dirty="$(printf '%s\n' "$critic_dirty" | grep -vE '^.. (ATTENTION|RISK-LOG)\.md$' || true)"
    fi
    # Base resolution reuses opencode-exec.sh's pattern (recorded base,
    # then origin/HEAD, then origin/dev, else main) against local refs
    # only -- no network/PR lookup. The recorded base is checked first
    # under both remote-tracking and local refs.
    base_name="$(git -C "$critic_dir" config --get "branch.opencode/$ticket.opencodeBase" 2>/dev/null || true)"
    if [ -n "$base_name" ]; then
      if git -C "$critic_dir" rev-parse --verify --quiet "refs/remotes/origin/$base_name^{commit}" >/dev/null 2>&1; then
        base_ref="refs/remotes/origin/$base_name"
      elif git -C "$critic_dir" rev-parse --verify --quiet "refs/heads/$base_name^{commit}" >/dev/null 2>&1; then
        base_ref="refs/heads/$base_name"
      fi
    fi
    if [ -z "$base_ref" ]; then
      local _critic_head_ref="" _critic_cand=""
      _critic_head_ref="$(git -C "$critic_dir" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
      if [ -n "$_critic_head_ref" ]; then
        base_name="${_critic_head_ref#refs/remotes/origin/}"
      elif git -C "$critic_dir" rev-parse --verify --quiet refs/remotes/origin/dev >/dev/null 2>&1; then
        base_name="dev"
      else
        base_name="main"
      fi
      for _critic_cand in "refs/remotes/origin/$base_name" "refs/remotes/origin/dev" "refs/remotes/origin/main" "refs/heads/dev" "refs/heads/main" "refs/heads/master" "refs/remotes/origin/master"; do
        if git -C "$critic_dir" rev-parse --verify --quiet "${_critic_cand}^{commit}" >/dev/null 2>&1; then
          base_ref="$_critic_cand"; break
        fi
      done
    fi
    # Evidence is the ticket branch when the wrapper created one (it
    # survives the wrapper's post-run branch restore); else HEAD.
    if git -C "$critic_dir" rev-parse --verify --quiet "refs/heads/opencode/$ticket^{commit}" >/dev/null 2>&1; then
      evidence="$(git -C "$critic_dir" rev-parse --verify --quiet "refs/heads/opencode/$ticket^{commit}" 2>/dev/null || true)"
    else
      evidence="$(git -C "$critic_dir" rev-parse --verify --quiet 'HEAD^{commit}' 2>/dev/null || true)"
    fi
    if [ -n "$base_ref" ] && [ -n "$evidence" ]; then
      merge_base="$(git -C "$critic_dir" merge-base "$evidence" "$base_ref" 2>/dev/null || true)"
    fi
    if [ -z "$merge_base" ] || [ -z "$evidence" ]; then
      # Evidence cannot be established for an editing lane: fail closed.
      if [ -n "$critic_dirty" ]; then
        critic_reason="pump: critic finished without commit evidence for $ticket"
      else
        critic_reason="pump: critic empty patch for $ticket"
      fi
    elif [ "$evidence" = "$merge_base" ]; then
      if [ -z "$critic_dirty" ]; then
        critic_reason="pump: critic empty patch for $ticket"
      else
        critic_reason="pump: critic finished without commit evidence for $ticket"
      fi
    elif git -C "$critic_dir" diff --quiet "$merge_base" "$evidence" 2>/dev/null; then
      # Ancestry advanced but tree is unchanged (--allow-empty / revert).
      critic_reason="pump: critic empty patch for $ticket"
    fi
    # Tip-moved evidence: a reused opencode/<ticket> branch carrying old
    # commits passes the whole-history checks above on a no-op run. Require
    # this run to have moved the tip (absent->present counts).
    if [ -z "$critic_reason" ]; then
      local tip_after="ABSENT"
      tip_after="$(git -C "$critic_dir" rev-parse --verify --quiet "refs/heads/opencode/$ticket^{commit}" 2>/dev/null || true)"
      [ -n "$tip_after" ] || tip_after="ABSENT"
      if [ "$tip_after" = "$tip_before" ]; then
        critic_reason="pump: critic empty patch for $ticket (no new commits)"
      elif [ "$tip_before" != "ABSENT" ] && git -C "$critic_dir" diff --quiet "$tip_before" "$tip_after" 2>/dev/null; then
        # Tip moved but tree identical (--allow-empty on a reused branch):
        # whole-history vs base still shows the old commits, so require a
        # real tree change since the snapshot (ABSENT-before keeps above).
        critic_reason="pump: critic empty patch for $ticket (empty commit)"
      fi
    fi
    if [ -z "$critic_reason" ] && [ -n "$critic_dirty" ]; then
      critic_reason="pump: critic dirty tree after run for $ticket"
    fi
    # E1: the git-status-failed reason wins over every evidence-derived
    # reason above; the ticket blocks, never finishes.
    if [ "$critic_status_failed" = "1" ]; then
      critic_reason="pump: critic git-status-failed for $ticket (git status exit $critic_dirty_rc in $critic_dir)"
    fi
    if [ -n "$critic_reason" ]; then
      # Blocked row needs no sidecar: remove it so stale-sweep cannot read
      # done,0 as finished-success after an owner unblock. Unlike the
      # exec-fail path above, which keeps failed,N deliberately as crash
      # evidence, critic fail removes the sidecar.
      rm -f "$pidfile"
      bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "$critic_reason" >/dev/null
      case "$critic_reason" in
        *"git-status-failed"*) echo "queue-pump: critic git-status-failed for $ticket; blocked, continuing" >&2 ;;
        *"empty patch"*) echo "queue-pump: critic empty patch for $ticket; blocked, continuing" >&2 ;;
        *"dirty tree after run"*) echo "queue-pump: critic dirty tree after run for $ticket; blocked, continuing" >&2 ;;
        *) echo "queue-pump: critic finished without commit evidence for $ticket; blocked, continuing" >&2 ;;
      esac
      return 2
    fi
  fi

return 0
}

run_one_finalize() { # <exec_code> -> 0 done, 2 continue loop (PREP_* restored by caller)
  local exec_code="${1:-0}" repo="$PREP_REPO" ticket="$PREP_TICKET" lane="$PREP_LANE"
  local have_dir="$PREP_HAVE_DIR" tip_before="$PREP_TIP_BEFORE" pidfile="$PREP_PIDFILE"
  local JOB_ID="$PREP_JOB_ID" exec_pid="$PREP_EXEC_PID" start_ts="$PREP_START_TS"

  # Outcome marker BEFORE clearing the job slot: normally the supervisor
  # already wrote it (executor pid, atomic). Only when it died before
  # writing does the pump write the fallback, preserving the sidecar's
  # recorded pid/start/job identity.
  _marker_now="$(cut -f4 "$pidfile" 2>/dev/null || true)"
  if [ -z "$_marker_now" ]; then
    local _cp="" _cs="" _cj="" _cm=""
    IFS=$'\t' read -r _cp _cs _cj _cm <"$pidfile" || true
    [ -n "$_cp" ] || _cp="$exec_pid"
    [ -n "$_cs" ] || _cs="$start_ts"
    [ -n "$_cj" ] || _cj="$JOB_ID"
    if [ "$exec_code" -eq 0 ]; then
      write_sidecar_marker "$pidfile" "$_cp" "$_cs" "$_cj" "done,0"
    else
      write_sidecar_marker "$pidfile" "$_cp" "$_cs" "$_cj" "failed,$exec_code"
    fi
  fi

  bash "$JOBS_BIN" clear --job-id "$JOB_ID" >/dev/null 2>&1 || true
  # stop-local runs ONCE in main after the final barrier (R2), not here.

  if [ "$exec_code" -ne 0 ]; then
    # Sidecar kept with the recorded failure: crash evidence for stale-sweep.
    bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: exec exited $exec_code" >/dev/null
    echo "queue-pump: exec failed for $ticket (exit $exec_code); blocked, continuing" >&2
    return 2
  fi

  _critic_rc=0
  critic_verdict || _critic_rc=$?
  [ "$_critic_rc" -eq 2 ] && return 2
  bash "$QUEUE_BIN" finish --repo "$repo" --ticket "$ticket" >/dev/null
  rm -f "$pidfile"
  echo "queue-pump: done repo=$repo ticket=$ticket"
  return 0
}
