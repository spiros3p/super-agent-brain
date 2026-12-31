#!/usr/bin/env bash
# Cron entrypoint that drains scripts/repo-queue.sh: each batch collects
# ALL currently-queued repos (1 active task per repo, in parallel across
# repos; no global parallel cap — local-only-sessions
# R2, ADR-015), finalizes each ticket as it ends (wait -n, S5/E1;
# per-pid wait fallback; no refill).
# Non-goals: this pump itself stays SINGLETON (flock below untouched,
# never parallelized), no two executors ever run in one checkout
# (next_queued running-row skip + per-repo locks), and no
# worktree/clone-per-worker (ADR-009). --max bounds finished tickets
# per drain (pre-R2 semantics restored): a ticket counts only when
# run_one_finalize returns 0; rc=2 prepares (blocked/parked/busy) do
# not consume budget, and a finalize rc=1 stops the drain.
# Zero-worktree rule (ADR-009): executors run in the repo main checkout on
# branch opencode/<ticket>; the wrapper (opencode-exec.sh) fetches +
# safe-attaches before exec. ensure-local runs ONCE before the drain loop
# (failure exits 1 before anything spawns); per ready repo, in order:
# repo-queue start, dispatch-guard re-run, orchestrator-jobs record
# (best-effort, record-only: failure warns and the spawn continues), the
# recorded dispatch (opencode-exec.sh with the stored brief), then
# orchestrator-jobs clear + queue finish/block. stop-local runs ONCE
# after the final barrier when >=1 ticket spawned (failure warns).
# Fail closed at every step (guard/exec failure blocks the ticket;
# ensure-local failure stops the pump exit 1). Post-run critics stop
# exit-0 runs claiming done with no landed work.
# A guard re-run quota (M1c) or token-scope (G4) refusal parks the ticket
# back to queued instead of blocking it, and this drain skips it thereafter
# (see run_one).
# The queue lock is held for mark
# transitions only, never across exec. Pickup-only: the pump never invents
# scope, it only runs what enqueue stored.
# Singleton: a non-blocking flock on queue-pump.lock; a second pump exits 0.
# State rule (single rule): the pump's resolved STATE (--state or
# REPO_QUEUE_STATE or <root>/.opencode-exec) is always exported as
# OPENCODE_EXEC_STATE, so launched executors, stuck scans (pump-prepare
# consecutive-failure check), and dispatch evidence land in one dir.
# Usage: queue-pump.sh [--state <dir>] [--root <dir>] [--max <n>]
# Exit 0 when the queue is drained or parked; 64 on policy refusal; 1 on error.
# pre_dispatch (consecutive-failure check), post_run (critics/outcome) hook points live here (see ORCHESTRATOR.md §Lifecycle hooks).
set -euo pipefail

fail() {
  echo "queue-pump: FAIL: $*" >&2
  exit 64
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
STATE_OVERRIDE=""
MAX="0"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --state) STATE_OVERRIDE="${2:?--state needs a value}"; shift 2 ;;
    --root) ROOT="${2:?--root needs a value}"; shift 2 ;;
    --max) MAX="${2:?--max needs a value}"; shift 2 ;;
    -h|--help) echo "usage: queue-pump.sh [--state <dir>] [--root <dir>] [--max <n>]"; exit 0 ;;
    -*) fail "unknown flag $1" ;;
    *) fail "unexpected arg $1" ;;
  esac
done

case "$MAX" in
  ''|*[!0-9]*) fail "--max must be a non-negative integer: $MAX" ;;
esac

ROOT="$(cd "$ROOT" && pwd -P)"
# --state > REPO_QUEUE_STATE > preset OPENCODE_EXEC_STATE > default.
STATE="${STATE_OVERRIDE:-${REPO_QUEUE_STATE:-${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}}}"
export REPO_QUEUE_STATE="$STATE"
# Always align executor state to the pump's explicit state choice.
export OPENCODE_EXEC_STATE="$STATE"
QUEUE_BIN="$ROOT/scripts/repo-queue.sh"
GUARD_BIN="$ROOT/scripts/dispatch-guard.sh"
EXEC_BIN="$ROOT/scripts/opencode-exec.sh"
SUP_BIN="$ROOT/scripts/queue-supervisor.sh"
MODE_BIN="$ROOT/scripts/executor-mode.sh"
JOBS_BIN="$ROOT/scripts/orchestrator-jobs.sh"
# shellcheck disable=SC2034 # read by run_one_prepare (pump-prepare.sh)
MAIN_DIR_BIN="$ROOT/scripts/main-dir.sh"
QUOTA_BIN="$ROOT/scripts/quota-meter.sh"
# shellcheck disable=SC1091
. "$ROOT/scripts/queue-lib.sh"
# shellcheck disable=SC1091
. "$ROOT/scripts/pump-queue.sh"
# shellcheck disable=SC1091
. "$ROOT/scripts/pump-prepare.sh"
# shellcheck disable=SC1091
. "$ROOT/scripts/pump-finalize.sh"

# Per-spawn job-id uniqueness (R2): queue-pump-<pid>-<epoch>-<counter>-<reposlug>.
# shellcheck disable=SC2034 # incremented by run_one_prepare (pump-prepare.sh)
QP_JOB_COUNTER=0

# Batch state (main-owned; run_one_prepare fills PREP_*, main snapshots
# them into B_* arrays per spawned ticket, run_one_finalize restores).
declare -a B_SUP_PIDS=() B_CODES=() B_REPOS=() B_TICKETS=() B_LANES=() \
  B_DIRS=() B_TIPS=() B_PIDFILES=() B_JOB_IDS=() B_EXEC_PIDS=() B_STARTS=()
PREP_REPO=""; PREP_TICKET=""; PREP_LANE=""; PREP_HAVE_DIR=""; PREP_TIP_BEFORE=""
PREP_PIDFILE=""; PREP_JOB_ID=""; PREP_EXEC_PID=""; PREP_START_TS=""

# Tickets parked by THIS pump process on a quota refusal (M1c):
# "repo<TAB>ticket" -> 1. next_queued() excludes them so a parked row
# (back to queued) is never re-picked in the same drain (loop safety);
# the next pump process retries them fresh.
# shellcheck disable=SC2034 # read by next_queued (pump-queue.sh), written by prepare/finalize paths
declare -A QP_PARKED_SKIP=()

# Per-batch prepare tries (main resets each batch): keys prepare already
# consumed without spawning this batch; next_queued excludes them so a
# busy-skip ticket is never re-picked inside the same collect loop.
# shellcheck disable=SC2034 # read by next_queued (pump-queue.sh)
declare -A QP_TRIED_SKIP=()

for b in "$QUEUE_BIN" "$GUARD_BIN" "$EXEC_BIN" "$SUP_BIN" "$MODE_BIN" "$JOBS_BIN"; do
  [ -x "$b" ] || { echo "queue-pump: ERROR: missing $b" >&2; exit 1; }
done

mkdir -p "$STATE" || { echo "queue-pump: ERROR: cannot create $STATE" >&2; exit 1; }

# Payload files are namespaced by repo AND ticket via queue_slug()
# (queue-lib.sh, shared with repo-queue.sh):
# <repo with / replaced by __>__<ticket>.<brief|args|blocked> so two repos
# sharing a ticket name never overwrite each other.

# Quota snapshot refresh before drain (sonnet-phase1 S3): when the
# snapshot is missing/stale (max age QUOTA_SNAPSHOT_MAX_AGE_SEC, default
# 3600 — same env + default as dispatch-guard.sh) run quota-meter.sh
# --snapshot. Path resolution mirrors dispatch-guard.sh:
# QUOTA_SNAPSHOT_FILE wins, else $OPENCODE_EXEC_STATE (this pump's
# resolved STATE, exported above) quota-snapshot.tsv. Fail-open: meter
# missing/failing warns and the drain continues; never aborts the pump.
refresh_quota_snapshot() {
  local max_age="${QUOTA_SNAPSHOT_MAX_AGE_SEC:-3600}" snap_path now ts age
  case "$max_age" in ''|*[!0-9]*) max_age=3600 ;; esac
  snap_path="${QUOTA_SNAPSHOT_FILE:-$STATE/quota-snapshot.tsv}"
  ts=""
  if [ -r "$snap_path" ]; then
    ts="$(awk -F'\t' '/^#/ { next } $1 == "ts_epoch" { next } $1 ~ /^[0-9]+$/ { print $1; exit }' "$snap_path" 2>/dev/null || true)"
  fi
  now="$(date +%s 2>/dev/null || true)"
  case "$now" in ''|*[!0-9]*) return 0 ;; esac
  case "$ts" in
    ''|*[!0-9]*)
      : ;; # missing/malformed: stale, refresh below
    *)
      age=$((now - ts))
      if [ "$age" -le "$max_age" ]; then
        return 0 # fresh: nothing to do
      fi
      ;;
  esac
  if [ ! -x "$QUOTA_BIN" ]; then
    echo "queue-pump: WARN quota snapshot missing/stale ($snap_path) and quota-meter.sh unavailable; continuing fail-open" >&2
    return 0
  fi
  local meter_rc=0
  bash "$QUOTA_BIN" --snapshot "$snap_path" || meter_rc=$?
  case "$meter_rc" in
    0|2|3) ;; # 2/3: snapshot written, usage >=80% / >=95% (quota-meter.sh)
    *) echo "queue-pump: WARN quota-meter refresh failed for $snap_path; continuing fail-open" >&2 ;;
  esac
  return 0
}

# Quota refresh BEFORE the singleton lock (v1 step 5, F06): the refresh
# makes a network call (quota-meter.sh curl, bounded by its timeouts);
# no network call may occur while the pump lock is held. Fail-open: a
# refresh failure warns inside refresh_quota_snapshot and a stale/absent
# snapshot proceeds exactly as before.
refresh_quota_snapshot || true

# Singleton: fail-closed quiet when another pump runs (cron overlap).
# The lock is held only around drain work (main below).
exec {PUMP_LOCK_FD}>"$STATE/queue-pump.lock" || { echo "queue-pump: ERROR: cannot open $STATE/queue-pump.lock" >&2; exit 1; }
if ! flock -n "$PUMP_LOCK_FD"; then
  echo "queue-pump: another pump holds the lock; exiting"
  exit 0
fi

main() {
  bash "$QUEUE_BIN" stale-sweep >/dev/null
  # ensure-local ONCE before the drain loop (R2; S3 infra exit retained):
  # failure exits 1 before anything spawns, queued rows stay queued.
  if ! bash "$MODE_BIN" ensure-local; then
    echo "queue-pump: ensure-local failed; stopping before any spawn" >&2
    exit 1
  fi
  local processed=0 spawned_total=0 next repo ticket rc remaining batch_stop
  local bi fin_rc key
  while true; do
    if [ "$MAX" != "0" ] && [ "$processed" -ge "$MAX" ]; then
      break
    fi
    batch_stop=0
    # Collect ALL currently-queued repos for this batch (next_queued order:
    # reviews first preserved), bounded by --max remaining. Same-repo tickets
    # never parallelize: run_one_prepare starts the queue row (running)
    # before the next pick, so next_queued's running-row skip excludes that
    # repo for the rest of the batch. --max counts finishes only (pre-R2
    # semantics): rc=2 prepares (blocked/parked/busy) never consume budget
    # (in-batch spawns count prospectively against remaining), and a
    # finalize rc=1 stops the drain.
    B_SUP_PIDS=(); B_CODES=(); B_REPOS=(); B_TICKETS=(); B_LANES=()
    B_DIRS=(); B_TIPS=(); B_PIDFILES=(); B_JOB_IDS=(); B_EXEC_PIDS=(); B_STARTS=()
    QP_TRIED_SKIP=()
    while true; do
      if [ "$MAX" != "0" ]; then
        remaining=$((MAX - processed - ${#B_SUP_PIDS[@]}))
        [ "$remaining" -gt 0 ] || break
      fi
      next="$(next_queued || true)"
      [ -n "$next" ] || break
      repo="${next%%$'\t'*}"
      ticket="${next#*$'\t'}"
      rc=0
      run_one_prepare "$repo" "$ticket" || rc=$?
      if [ "$rc" -eq 0 ]; then
        B_SUP_PIDS+=("$PREP_EXEC_PID"); B_CODES+=("0")
        B_REPOS+=("$PREP_REPO"); B_TICKETS+=("$PREP_TICKET"); B_LANES+=("$PREP_LANE")
        B_DIRS+=("$PREP_HAVE_DIR"); B_TIPS+=("$PREP_TIP_BEFORE")
        B_PIDFILES+=("$PREP_PIDFILE"); B_JOB_IDS+=("$PREP_JOB_ID")
        B_EXEC_PIDS+=("$PREP_EXEC_PID"); B_STARTS+=("$PREP_START_TS")
        spawned_total=$((spawned_total + 1))
      else
        # rc==2: ticket consumed without spawn (blocked/parked/busy-skip);
        # does NOT count toward --max (pre-R2 semantics), and is never
        # re-picked this batch (parked tickets also stay skip-listed
        # process-wide in QP_PARKED_SKIP).
        key="$repo"$'\t'"$ticket"
        # shellcheck disable=SC2034 # read by next_queued (pump-queue.sh)
        QP_TRIED_SKIP["$key"]=1
      fi
    done
    if [ "${#B_SUP_PIDS[@]}" -eq 0 ]; then
      break
    fi
    # Finish-as-each-ends (sonnet-audit S5/E1): reap completions with
    # wait -n (pid->slot map) and finalize each job as it ends; batch
    # collect above is unchanged and slots are NOT refilled. Accounting
    # identical to the old barrier (processed++ on fin rc0, rc2 continue,
    # fin rc1 stops the drain after draining remaining waits). Fallback:
    # capability seeded per batch via pump_wait_n_supported (bash >= 5.1
    # for wait -n -p; older bashes reject -p with EX_USAGE rc2), and any
    # nonzero wait -n -p result with an empty pid flips immediately —
    # reap remaining slots with per-pid waits in batch order through
    # the same finalize path (never loops unfinalized).
    declare -A B_DONE=()
    local _waitn_ok=1 _wpid="" _wrc=0 _fb_slot=-1
    pump_wait_n_supported || _waitn_ok=0
    while [ "${#B_DONE[@]}" -lt "${#B_SUP_PIDS[@]}" ]; do
      _wpid=""; _wrc=0
      if [ "$_waitn_ok" -eq 1 ]; then
        wait -n -p _wpid 2>/dev/null || _wrc=$?
        if [ -z "$_wpid" ]; then
          _waitn_ok=0
        fi
      fi
      if [ "$_waitn_ok" -eq 0 ]; then
        _fb_slot=-1
        for ((bi = 0; bi < ${#B_SUP_PIDS[@]}; bi++)); do
          [ -z "${B_DONE[$bi]:-}" ] && { _fb_slot=$bi; break; }
        done
        [ "$_fb_slot" -ge 0 ] || break
        _wpid="${B_SUP_PIDS[$_fb_slot]}"; _wrc=0
        wait "$_wpid" || _wrc=$?
        bi="$_fb_slot"
      else
        for ((bi = 0; bi < ${#B_SUP_PIDS[@]}; bi++)); do
          [ "${B_SUP_PIDS[$bi]}" = "$_wpid" ] && break
        done
        [ "$bi" -lt "${#B_SUP_PIDS[@]}" ] || break
      fi
      B_CODES[bi]="$_wrc"; B_DONE["$bi"]=1
      PREP_REPO="${B_REPOS[bi]}"; PREP_TICKET="${B_TICKETS[bi]}"
      PREP_LANE="${B_LANES[bi]}"; PREP_HAVE_DIR="${B_DIRS[bi]}"
      PREP_TIP_BEFORE="${B_TIPS[bi]}"; PREP_PIDFILE="${B_PIDFILES[bi]}"
      PREP_JOB_ID="${B_JOB_IDS[bi]}"; PREP_EXEC_PID="${B_EXEC_PIDS[bi]}"
      PREP_START_TS="${B_STARTS[bi]}"
      fin_rc=0
      run_one_finalize "$_wrc" || fin_rc=$?
      if [ "$fin_rc" -eq 0 ]; then
        processed=$((processed + 1))
      fi
      if [ "$fin_rc" -eq 1 ]; then
        batch_stop=1
        break
      fi
    done
    if [ "$batch_stop" -eq 1 ]; then
      # Old barrier waited every member before stopping: drain the
      # remaining waits (unfinalized, as before) so no job is orphaned.
      for ((bi = 0; bi < ${#B_SUP_PIDS[@]}; bi++)); do
        [ -n "${B_DONE[$bi]:-}" ] && continue
        wait "${B_SUP_PIDS[bi]}" 2>/dev/null || true
      done
    fi
    if [ "$batch_stop" = "1" ]; then
      break
    fi
  done
  # stop-local ONCE after the final barrier, only when >=1 ticket spawned;
  # failure warns and never changes the drain outcome.
  if [ "$spawned_total" -ge 1 ]; then
    bash "$MODE_BIN" stop-local >/dev/null 2>&1 \
      || echo "queue-pump: WARN: stop-local failed; continuing" >&2
  fi
  echo "queue-pump: queue drained (done: $processed)"
}

main
