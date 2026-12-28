#!/usr/bin/env bash
# Local executor job ledger. Up to LOCAL_MAX_EXECUTORS local executors
# globally (audit-p0 B3): record refuses beyond the cap (exit 64). Cap
# resolves SABO_LOCAL_WORKERS (env wins) > LOCAL_MAX_EXECUTORS in
# workspace.conf > 1 (default 1 = ADR-009 serial semantics); invalid
# (non-integer/<1) fails closed exit 64. The OS slot locks in
# opencode-exec.sh remain the hard enforcement; this ledger is the
# orchestration record the pump checks after spawn.
# Watchdog-friendly: plain TSV state, `clear` frees slots after a kill,
# dead-pid rows are pruned automatically on record/list.
# Usage:
#   orchestrator-jobs.sh record --job-id <id> --ticket <short> [--lane <lane>] [--pid <pid>]
#   orchestrator-jobs.sh list
#   orchestrator-jobs.sh clear --job-id <id> | --all
# State: ${ORCHESTRATOR_JOBS_FILE:-<root>/.opencode-exec/orchestrator-jobs.tsv}
# Exit 64 on policy violation (over local cap), 1 on state misuse.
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
if [ -f "$ROOT/scripts/conf-lib.sh" ]; then
  # shellcheck disable=SC1091
  . "$ROOT/scripts/conf-lib.sh"
fi

# Local cap (audit-p0 B3): SABO_LOCAL_WORKERS env wins, else
# LOCAL_MAX_EXECUTORS from workspace.conf, else 1. Prints the cap;
# invalid values print nothing and return 64 (callers fail_policy).
jobs_local_cap() {
  local _v=""
  if [ -n "${SABO_LOCAL_WORKERS:-}" ]; then
    _v="$SABO_LOCAL_WORKERS"
  elif type conf_value >/dev/null 2>&1; then
    _v="$(conf_value "$ROOT/scripts/workspace.conf" LOCAL_MAX_EXECUTORS)"
  fi
  case "${_v:-1}" in
    ''|*[!0-9]*) return 64 ;;
  esac
  _v="$((10#${_v:-1}))"
  [ "$_v" -ge 1 ] || return 64
  printf '%s' "$_v"
}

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
  mkdir -p "$(dirname "$JOBS_FILE")"
  [ -f "$JOBS_FILE" ] || printf '%s\n' "$HEADER" >"$JOBS_FILE"
}

# Serialize every read-prune-write cycle: two concurrent records must not
# both observe an empty ledger. Lock lives beside the ledger; released at exit.
# The ledger directory is created BEFORE the lock file is opened; the header
# itself is written by ensure_file only after the lock is held, so two
# concurrent first records cannot truncate each other's rows.
acquire_lock() {
  command -v flock >/dev/null 2>&1 || fail_state "missing flock (util-linux): cannot lock jobs ledger"
  mkdir -p "$(dirname "$JOBS_FILE")"
  exec {JOBS_LOCK_FD}>"$JOBS_FILE.lock"
  flock "$JOBS_LOCK_FD" || fail_state "cannot acquire jobs ledger lock"
}

# Drop rows whose recorded pid is dead (zombie or recycled-PID aware via
# job_pid_alive). Rows without a pid stay active. Legacy 6-column rows read
# pid_starttime as empty and keep the zombie-aware fallback.
prune_stale() {
  local tmp="$JOBS_FILE.prune.$$"
  local header_line
  header_line="$(head -n 1 "$JOBS_FILE")"
  # Normalize a legacy 6-column (or blank bootstrap) header to the current
  # schema under the lock; rows below may carry the trailing starttime.
  case "$header_line" in
    "$HEADER") ;;
    *) header_line="$HEADER" ;;
  esac
  printf '%s\n' "$header_line" >"$tmp"
  tail -n +2 "$JOBS_FILE" | while IFS=$'\t' read -r jid ticket lane pid epoch iso pstart; do
    [ -n "${jid:-}" ] || continue
    if [ -n "${pid:-}" ] && [ "$pid" != "-" ]; then
      if job_pid_alive "$pid" "${pstart:-}"; then
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$jid" "$ticket" "$lane" "$pid" "$epoch" "$iso" "${pstart:-}" >>"$tmp"
      else
        echo "orchestrator-jobs: pruned stale job_id=$jid ticket=$ticket pid=$pid" >&2
      fi
    else
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$jid" "$ticket" "$lane" "$pid" "$epoch" "$iso" "${pstart:-}" >>"$tmp"
    fi
  done
  mv "$tmp" "$JOBS_FILE"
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
    LOCAL_CAP_RAW="${SABO_LOCAL_WORKERS:-}"
    if [ -z "$LOCAL_CAP_RAW" ] && type conf_value >/dev/null 2>&1; then
      LOCAL_CAP_RAW="$(conf_value "$ROOT/scripts/workspace.conf" LOCAL_MAX_EXECUTORS)"
    fi
    LOCAL_CAP="$(jobs_local_cap)" || fail_policy "invalid LOCAL_MAX_EXECUTORS '$LOCAL_CAP_RAW' (want integer >=1, or unset for 1)"
    acquire_lock
    ensure_file
    prune_stale
    EXISTING="$(active_row || true)"
    ACTIVE_COUNT="$(awk -F'\t' 'NR > 1 && $1 != "" { n++ } END { print n + 0 }' "$JOBS_FILE")"
    # Idempotency checked against ALL active rows before any cap refusal:
    # re-recording an existing job succeeds even at the cap (e.g. j2 of 2).
    if awk -F'\t' -v j="$JOB_ID" 'NR > 1 && $1 == j { found=1 } END { exit(found ? 0 : 1) }' "$JOBS_FILE"; then
      echo "orchestrator-jobs: record: job_id=$JOB_ID already tracked (idempotent)" >&2
      exit 0
    fi
    if [ -n "$EXISTING" ]; then
      EXISTING_JID="$(printf '%s' "$EXISTING" | cut -f1)"
      EXISTING_TICKET="$(printf '%s' "$EXISTING" | cut -f2)"
      if [ "$LOCAL_CAP" = "1" ]; then
        fail_policy "second local denied: active job_id=$EXISTING_JID ticket=$EXISTING_TICKET; clear it (watchdog: kill then clear) before recording job_id=$JOB_ID ticket=$TICKET"
      fi
      if [ "$ACTIVE_COUNT" -ge "$LOCAL_CAP" ]; then
        fail_policy "local executor cap reached ($ACTIVE_COUNT active, cap $LOCAL_CAP): active job_id=$EXISTING_JID ticket=$EXISTING_TICKET; clear it (watchdog: kill then clear) before recording job_id=$JOB_ID ticket=$TICKET"
      fi
    fi
    TS_EPOCH="$(date +%s)"
    TS_ISO="$(date -u +%FT%TZ)"
    PID_START=""
    if [ "$PID" != "-" ] && type proc_state_start >/dev/null 2>&1; then
      PID_START="$(proc_state_start "$PID" 2>/dev/null | awk '{print $2}' || true)"
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$JOB_ID" "$TICKET" "$LANE" "$PID" "$TS_EPOCH" "$TS_ISO" "$PID_START" >>"$JOBS_FILE"
    echo "orchestrator-jobs: recorded job_id=$JOB_ID ticket=$TICKET lane=$LANE"
    ;;
  list)
    acquire_lock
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
    acquire_lock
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
      echo "orchestrator-jobs: cleared all (slot free)"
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
    echo "orchestrator-jobs: cleared job_id=$CLEAR_JID (slot free)"
    ;;
  -h|--help|help) usage; exit 64 ;;
  *) fail_policy "unknown command $CMD" ;;
esac
