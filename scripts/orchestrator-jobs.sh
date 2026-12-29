#!/usr/bin/env bash
# Local executor job ledger (record-only, local-only-sessions R2): no
# parallel cap — record never refuses for concurrency, and a ledger WRITE
# failure warns on stderr and still exits 0 (best-effort evidence, never
# a refusal). Duplicate job-id re-record is idempotent-ok. Per-repo
# serialization stays enforcement (queue running row + repo flock in
# opencode-exec.sh); this ledger is the orchestration record only.
# Watchdog-friendly: plain TSV state, dead-pid rows are pruned automatically
# on record/list.
# Usage:
#   orchestrator-jobs.sh record --job-id <id> --ticket <short> [--lane <lane>] [--pid <pid>]
#   orchestrator-jobs.sh list
#   orchestrator-jobs.sh clear --job-id <id> | --all
# State: ${ORCHESTRATOR_JOBS_FILE:-<root>/.opencode-exec/orchestrator-jobs.tsv}
# Exit 64 on policy violation (bad record args), 1 on state misuse
# (list/clear); record write failures exit 0 with a WARN.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
JOBS_FILE="${ORCHESTRATOR_JOBS_FILE:-$ROOT/.opencode-exec/orchestrator-jobs.tsv}"
HEADER="job_id	ticket	lane	pid	started_epoch	started_iso	pid_starttime"
# Shared /proc liveness (queue-lib.sh: pid_alive/proc_state_start). Sourcing
# is side-effect free; when absent, job_pid_alive falls back to a zombie check.
if [ -f "$ROOT/scripts/queue-lib.sh" ]; then
  # shellcheck disable=SC1091
  . "$ROOT/scripts/queue-lib.sh"
fi
# Liveness for a ledger row: with a recorded starttime, pin pid+starttime
# (a recycled PID or a zombie reads dead); legacy rows without one fall back
# to kill -0 plus the zombie check. Rows without a pid stay active (caller
# handles pid "-" before calling).
job_pid_alive() { # <pid> <pid_starttime-or-empty>
  local pid="$1" pstart="${2:-}"
  if [ -n "$pstart" ] && type pid_alive >/dev/null 2>&1; then
    pid_alive "$pid" "$pstart"
    return $?
  fi
  kill -0 "$pid" 2>/dev/null || return 1
  local state=""
  if type proc_state_start >/dev/null 2>&1; then
    state="$(proc_state_start "$pid" 2>/dev/null | awk '{print $1}' || true)"
  else
    state="$(awk '{print $3}' "/proc/$pid/stat" 2>/dev/null || true)"
  fi
  # Empty state = the pid vanished mid-check: read dead, never alive.
  [ -n "$state" ] && [ "$state" != "Z" ]
}

usage() {
  cat <<EOF >&2
usage: $(basename "$0") record --job-id <id> --ticket <short> [--lane <lane>] [--pid <pid>]
       $(basename "$0") list
       $(basename "$0") clear --job-id <id> | --all
EOF
}

fail_policy() { echo "orchestrator-jobs: REFUSE: $*" >&2; exit 64; }
fail_state() { echo "orchestrator-jobs: ERROR: $*" >&2; exit 1; }

[ "$#" -ge 1 ] || { usage; exit 64; }
CMD="$1"; shift

ensure_file() {
  mkdir -p "$(dirname "$JOBS_FILE")" || return 1
  [ -f "$JOBS_FILE" ] || printf '%s\n' "$HEADER" >"$JOBS_FILE" || return 1
}

# Serialize every read-prune-write cycle: two concurrent records must not
# both observe an empty ledger. Lock lives beside the ledger; released at exit.
# The ledger directory is created BEFORE the lock file is opened; the header
# itself is written by ensure_file only after the lock is held, so two
# concurrent first records cannot truncate each other's rows.
acquire_lock() { # nonzero on failure; callers decide (record: WARN+0, list/clear: fail_state)
  command -v flock >/dev/null 2>&1 || return 1
  mkdir -p "$(dirname "$JOBS_FILE")" || return 1
  exec {JOBS_LOCK_FD}>"$JOBS_FILE.lock" || return 1
  flock "$JOBS_LOCK_FD" || return 1
}

# Drop rows whose recorded pid is dead (zombie or recycled-PID aware via
# job_pid_alive). Rows without a pid stay active. Legacy 6-column rows read
# pid_starttime as empty and keep the zombie-aware fallback.
prune_stale() {
  local tmp="$JOBS_FILE.prune.$$"
  local header_line
  local -a pipe_status
  # Explicit status checks (record calls this via `|| record_warn_fail`,
  # which suppresses set -e inside this function): on ANY failure below,
  # rm the temp and return nonzero with the existing ledger untouched —
  # never mv a partial/header-only temp over it.
  header_line="$(head -n 1 "$JOBS_FILE")" || { rm -f "$tmp"; return 1; }
  # Normalize a legacy 6-column (or blank bootstrap) header to the current
  # schema under the lock; rows below may carry the trailing starttime.
  case "$header_line" in
    "$HEADER") ;;
    *) header_line="$HEADER" ;;
  esac
  printf '%s\n' "$header_line" >"$tmp" || { rm -f "$tmp"; return 1; }
  tail -n +2 "$JOBS_FILE" | while IFS=$'\t' read -r jid ticket lane pid epoch iso pstart; do
    [ -n "${jid:-}" ] || continue
    if [ -n "${pid:-}" ] && [ "$pid" != "-" ]; then
      if job_pid_alive "$pid" "${pstart:-}"; then
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$jid" "$ticket" "$lane" "$pid" "$epoch" "$iso" "${pstart:-}" >>"$tmp" || exit 1
      else
        echo "orchestrator-jobs: pruned stale job_id=$jid ticket=$ticket pid=$pid" >&2
      fi
    else
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$jid" "$ticket" "$lane" "$pid" "$epoch" "$iso" "${pstart:-}" >>"$tmp" || exit 1
    fi
  done
  pipe_status=("${PIPESTATUS[@]}")
  if [ "${pipe_status[0]:-1}" -ne 0 ] || [ "${pipe_status[1]:-1}" -ne 0 ]; then
    rm -f "$tmp"; return 1
  fi
  mv "$tmp" "$JOBS_FILE" || { rm -f "$tmp"; return 1; }
}

active_row() {
  awk -F'\t' 'NR > 1 && $1 != "" { print; exit 0 }' "$JOBS_FILE"
}

case "$CMD" in
  record)
    JOB_ID=""; TICKET=""; LANE="build"; PID="-"
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --job-id) JOB_ID="${2:?--job-id needs a value}"; shift 2 ;;
        --ticket) TICKET="${2:?--ticket needs a value}"; shift 2 ;;
        --lane) LANE="${2:?--lane needs a value}"; shift 2 ;;
        --pid) PID="${2:?--pid needs a value}"; shift 2 ;;
        -h|--help) usage; exit 64 ;;
        -*) fail_policy "unknown flag $1" ;;
        *) fail_policy "unexpected arg $1" ;;
      esac
    done
    [ -n "$JOB_ID" ] || fail_policy "--job-id is required"
    [ -n "$TICKET" ] || fail_policy "--ticket is required"
    case "$JOB_ID" in *[$' \t\n']*) fail_policy "--job-id must not contain whitespace" ;; esac
    [[ "$TICKET" =~ ^[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)*$ ]] || fail_policy "ticket must be kebab-case, dots allowed for versions: $TICKET"
    [[ "$LANE" =~ ^[a-z0-9][a-z0-9-]*$ ]] || fail_policy "lane must be kebab-case: $LANE"
    if [ "$PID" != "-" ]; then
      [[ "$PID" =~ ^[0-9]+$ ]] || fail_policy "--pid must be numeric: $PID"
    fi
    case "$JOB_ID$TICKET$LANE" in *$'\t'*|*$'\n'*) fail_policy "fields must not contain tabs or newlines" ;; esac
    # Record-only (R2): no cap refusal ever. Any ledger WRITE failure
    # (lock/ensure/prune/append) warns on stderr and exits 0 best-effort.
    record_warn_fail() {
      echo "orchestrator-jobs: WARN: ledger write failed for job_id=$JOB_ID ticket=$TICKET ($JOBS_FILE); record skipped (best-effort, record-only ledger)" >&2
      exit 0
    }
    acquire_lock || record_warn_fail
    ensure_file || record_warn_fail
    prune_stale || record_warn_fail
    # Idempotency: re-recording an existing job-id is ok (no duplicate row).
    if awk -F'\t' -v j="$JOB_ID" 'NR > 1 && $1 == j { found=1 } END { exit(found ? 0 : 1) }' "$JOBS_FILE"; then
      echo "orchestrator-jobs: record: job_id=$JOB_ID already tracked (idempotent)" >&2
      exit 0
    fi
    TS_EPOCH="$(date +%s)"
    TS_ISO="$(date -u +%FT%TZ)"
    PID_START=""
    if [ "$PID" != "-" ] && type proc_state_start >/dev/null 2>&1; then
      PID_START="$(proc_state_start "$PID" 2>/dev/null | awk '{print $2}' || true)"
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$JOB_ID" "$TICKET" "$LANE" "$PID" "$TS_EPOCH" "$TS_ISO" "$PID_START" >>"$JOBS_FILE" || record_warn_fail
    echo "orchestrator-jobs: recorded job_id=$JOB_ID ticket=$TICKET lane=$LANE"
    ;;
  list)
    acquire_lock || fail_state "cannot acquire jobs ledger lock"
    ensure_file
    prune_stale
    EXISTING="$(active_row || true)"
    if [ -z "$EXISTING" ]; then
      echo "orchestrator-jobs: empty (no active local executor)"
      exit 0
    fi
    printf '%s\n' "$HEADER"
    awk -F'\t' 'NR > 1 && $1 != "" { print }' "$JOBS_FILE"
    ;;
  clear)
    CLEAR_JID=""; CLEAR_ALL=0
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --job-id) CLEAR_JID="${2:?--job-id needs a value}"; shift 2 ;;
        --all) CLEAR_ALL=1; shift ;;
        -h|--help) usage; exit 64 ;;
        -*) fail_policy "unknown flag $1" ;;
        *) fail_policy "unexpected arg $1" ;;
      esac
    done
    acquire_lock || fail_state "cannot acquire jobs ledger lock"
    ensure_file
    if [ "$CLEAR_ALL" = "1" ]; then
      # Refuse to free the slot under a live executor; dead rows were the
      # watchdog's kill-then-clear path, alive rows must clear by job-id.
      _live=""
      while IFS=$'\t' read -r _jid _t _l _pid _e _i _ps; do
        [ -n "${_jid:-}" ] || continue
        if [ -n "${_pid:-}" ] && [ "$_pid" != "-" ] && job_pid_alive "$_pid" "${_ps:-}"; then
          _live="$_live $_jid(pid=$_pid)"
        fi
      done < <(tail -n +2 "$JOBS_FILE")
      [ -z "$_live" ] || fail_policy "clear --all refused: live job(s) running:$_live (kill then clear by --job-id)"
      printf '%s\n' "$HEADER" >"$JOBS_FILE"
      echo "orchestrator-jobs: cleared all"
      exit 0
    fi
    [ -n "$CLEAR_JID" ] || fail_state "clear needs --job-id <id> or --all"
    if ! awk -F'\t' -v j="$CLEAR_JID" 'NR > 1 && $1 == j { found=1 } END { exit(found ? 0 : 1) }' "$JOBS_FILE"; then
      fail_state "no such job_id=$CLEAR_JID"
    fi
    tmp="$JOBS_FILE.clear.$$"
    printf '%s\n' "$HEADER" >"$tmp"
    awk -F'\t' -v j="$CLEAR_JID" 'NR == 1 || $1 != j' "$JOBS_FILE" | tail -n +2 >>"$tmp" || true
    mv "$tmp" "$JOBS_FILE"
    echo "orchestrator-jobs: cleared job_id=$CLEAR_JID"
    ;;
  -h|--help|help) usage; exit 64 ;;
  *) fail_policy "unknown command $CMD" ;;
esac
