#!/usr/bin/env bash
# Cron entrypoint that drains scripts/repo-queue.sh, one ticket at a time.
# Zero-worktree rule (ADR-009): executors run in the repo main checkout on
# branch opencode/<ticket>; the wrapper (opencode-exec.sh) fetches +
# safe-attaches before exec. Per ready repo, in order: repo-queue start,
# dispatch-guard re-run, executor-mode ensure-local, orchestrator-jobs record,
# the recorded dispatch (opencode-exec.sh with the stored brief), then
# orchestrator-jobs clear + queue finish + executor-mode stop-local.
# Fail closed at every step (guard/exec failure blocks the ticket; infra
# failure requeues and stops the pump). The queue lock is held for mark
# transitions only, never across exec. Pickup-only: the pump never invents
# scope, it only runs what enqueue stored.
# Singleton: a non-blocking flock on queue-pump.lock; a second pump exits 0.
# Memory floor (ROUTING.md): under 500MB available stops the whole pump.
# Usage: queue-pump.sh [--state <dir>] [--root <dir>] [--max <n>]
# Exit 0 when the queue is drained or parked; 64 on policy refusal; 1 on error.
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
STATE="${STATE_OVERRIDE:-${REPO_QUEUE_STATE:-$ROOT/.opencode-exec}}"
export REPO_QUEUE_STATE="$STATE"
QUEUE_BIN="$ROOT/scripts/repo-queue.sh"
GUARD_BIN="$ROOT/scripts/dispatch-guard.sh"
EXEC_BIN="$ROOT/scripts/opencode-exec.sh"
MODE_BIN="$ROOT/scripts/executor-mode.sh"
JOBS_BIN="$ROOT/scripts/orchestrator-jobs.sh"
MAIN_DIR_BIN="$ROOT/scripts/main-dir.sh"
# shellcheck disable=SC1091
. "$ROOT/scripts/queue-lib.sh"

for b in "$QUEUE_BIN" "$GUARD_BIN" "$EXEC_BIN" "$MODE_BIN" "$JOBS_BIN"; do
  [ -x "$b" ] || { echo "queue-pump: ERROR: missing $b" >&2; exit 1; }
done

# Singleton: fail-closed quiet when another pump runs (cron overlap).
mkdir -p "$STATE" || { echo "queue-pump: ERROR: cannot create $STATE" >&2; exit 1; }
exec {PUMP_LOCK_FD}>"$STATE/queue-pump.lock" || { echo "queue-pump: ERROR: cannot open $STATE/queue-pump.lock" >&2; exit 1; }
if ! flock -n "$PUMP_LOCK_FD"; then
  echo "queue-pump: another pump holds the lock; exiting"
  exit 0
fi

mem_ok() {
  local avail
  avail="$(free -m 2>/dev/null | awk '/^Mem:/ { print $7 }' || true)"
  [ -n "$avail" ] || return 0 # no free(1): do not block
  [ "$avail" -ge 500 ]
}

# Next queued ticket in drain order (reviews first, oldest first), skipping
# repos that already have a running row. Prints "<repo>\t<ticket>" or empty.
next_queued() {
  bash "$QUEUE_BIN" list 2>/dev/null | tail -n +2 | awk -F'\t' '
    $5 == "running" { busy[$1] = 1 }
    $5 == "queued" && !($1 in seen) { order[++n] = $1 "\t" $2; seen[$1] = 1 }
    END { for (i = 1; i <= n; i++) { split(order[i], p, "\t"); if (!(p[1] in busy)) { print order[i]; exit 0 } } }
  '
}

# Payload files are namespaced by repo AND ticket via queue_slug()
# (queue-lib.sh, shared with repo-queue.sh):
# <repo with / replaced by __>__<ticket>.<brief|args|blocked> so two repos
# sharing a ticket name never overwrite each other.

brief_of() { # <repo> <ticket> -> brief path
  local f="$STATE/queue/$(queue_slug "$1")__$2.brief"
  [ -f "$f" ] || { echo "queue-pump: ERROR: missing brief for repo $1 ticket $2 ($f)" >&2; return 1; }
  printf '%s' "$f"
}

read_args() { # <repo> <ticket> -> fills ARGS array; nonzero on missing/malformed
  ARGS=()
  local f="$STATE/queue/$(queue_slug "$1")__$2.args" line
  [ -f "$f" ] || { echo "queue-pump: ERROR: missing args for repo $1 ticket $2 ($f)" >&2; return 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] || { echo "queue-pump: ERROR: blank line in args file $f" >&2; return 1; }
    ARGS+=("$line")
  done <"$f"
  [ "${#ARGS[@]}" -gt 0 ] || { echo "queue-pump: ERROR: empty args file $f" >&2; return 1; }
}

arg_value() { # <flag> -> value following the flag in ARGS, empty when absent
  local flag="$1" i
  for ((i = 0; i + 1 < ${#ARGS[@]}; i++)); do
    if [ "${ARGS[$i]}" = "$flag" ]; then printf '%s' "${ARGS[$((i + 1))]}"; return 0; fi
  done
  printf ''
}

# Running-executor sidecar (shared convention with repo-queue.sh stale-sweep):
# queue/<slug>__<ticket>.running holds "child_pid<TAB>starttime<TAB>job_id".
# Written right after spawn, removed on clean finish. A dead pump leaves it
# behind, which is exactly the evidence stale-sweep needs.
exec_pidfile() { # <repo> <ticket> -> sidecar path
  printf '%s' "$STATE/queue/$(queue_slug "$1")__$2.running"
}

proc_starttime() { # <pid> -> /proc/<pid>/stat field 22 (empty when gone)
  [ -r "/proc/$1/stat" ] || { printf ''; return 0; }
  awk '{print $22}' "/proc/$1/stat" 2>/dev/null || true
}

run_one() { # <repo> <ticket> -> 0 done, 1 stop pump, 2 continue loop
  local repo="$1" ticket="$2" brief
  if ! read_args "$repo" "$ticket"; then
    bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: missing/malformed args file" >/dev/null 2>&1 || true; return 2
  fi
  brief="$(brief_of "$repo" "$ticket")" || { bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: missing brief file" >/dev/null 2>&1 || true; return 2; }

  # Verify the recorded --dir is the main checkout for this repo before
  # running anything (a stale or cross-repo args file blocks instead of
  # executing in the wrong tree).
  local have_dir want_dir lane
  have_dir="$(arg_value --dir)"
  want_dir="$(bash "$MAIN_DIR_BIN" --root "$ROOT" --repo "$repo" 2>/dev/null || true)"
  if [ -z "$have_dir" ] || [ -z "$want_dir" ] || [ "$have_dir" != "$want_dir" ]; then
    bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: dir mismatch for repo $repo" >/dev/null 2>&1 || true
    return 2
  fi
  lane="$(arg_value --lane)"

  if ! bash "$QUEUE_BIN" start --repo "$repo" --ticket "$ticket" --pid "$$"; then
    return 2 # repo busy (or lost race): skip this repo this pass
  fi

  # Guard re-run with the recorded args. Dirty tree or policy drift blocks.
  if ! bash "$GUARD_BIN" "${ARGS[@]}"; then
    bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: dispatch-guard re-run failed" >/dev/null
    return 2
  fi

  if ! bash "$MODE_BIN" ensure-local; then
    bash "$QUEUE_BIN" requeue --repo "$repo" --ticket "$ticket" >/dev/null
    echo "queue-pump: ensure-local failed; requeued $ticket, stopping" >&2
    return 1
  fi

  # Spawn the executor FIRST so the ledger records the real child PID + its
  # /proc starttime (never the pump's own $$): stale-sweep requeueing a live
  # executor was the audit-#11 double-run window. If the pump dies here, the
  # child still runs and the sidecar + job row keep the ticket un-sweepable.
  local exec_pid start_ts pidfile exec_code=0 JOB_ID _stat_fields
  JOB_ID="queue-pump-$$-$(date +%s)"
  # Sidecar path computed BEFORE spawn; written immediately after $! with
  # bash builtins only (no forks): a kill -9 in a fork window here would
  # leave a live executor with no sidecar and no job row for stale-sweep
  # to see (the double-run window).
  pidfile="$(exec_pidfile "$repo" "$ticket")"
  # Close the pump singleton lock FD in the child: an executor must not
  # inherit it (a dead pump would otherwise leave the lock held by the
  # executor's whole process tree, wedging every future pump). Executor
  # liveness is tracked by the sidecar + jobs ledger, not this lock.
  # setsid: the executor leads its own process group so a record-refusal
  # kill reaches the whole tree (wrapper + opencode), not just the wrapper.
  if command -v setsid >/dev/null 2>&1; then
    setsid bash "$EXEC_BIN" "${ARGS[@]}" -- "$(cat "$brief")" {PUMP_LOCK_FD}>&- &
  else
    bash "$EXEC_BIN" "${ARGS[@]}" -- "$(cat "$brief")" {PUMP_LOCK_FD}>&- &
  fi
  exec_pid=$!
  start_ts=""
  if [ -r "/proc/$exec_pid/stat" ]; then
    read -ra _stat_fields </proc/"$exec_pid"/stat 2>/dev/null || true
    start_ts="${_stat_fields[21]:-}"
  fi
  printf '%s\t%s\t%s\n' "$exec_pid" "$start_ts" "$JOB_ID" >"$pidfile"

  if ! bash "$JOBS_BIN" record --job-id "$JOB_ID" --ticket "$ticket" --lane "${lane:-build}" --pid "$exec_pid" >/dev/null; then
    # Second local somewhere: kill the executor's whole process group
    # (negative pid; falls back to the wrapper pid) — never leave it loose.
    kill -TERM -- "-$exec_pid" 2>/dev/null || kill "$exec_pid" 2>/dev/null || true
    wait "$exec_pid" 2>/dev/null || true
    rm -f "$pidfile"
    bash "$QUEUE_BIN" requeue --repo "$repo" --ticket "$ticket" >/dev/null
    echo "queue-pump: jobs record refused (second local); requeued $ticket, stopping" >&2
    return 1
  fi

  wait "$exec_pid" || exec_code=$?

  # Record the outcome in the sidecar BEFORE clearing the job slot: if the
  # pump dies in this window, stale-sweep can still finish (done,0) or
  # requeue (failed,N / no marker) without re-running known-good work.
  if [ "$exec_code" -eq 0 ]; then
    printf '%s\t%s\t%s\t%s\n' "$exec_pid" "$start_ts" "$JOB_ID" "done,0" >"$pidfile"
  fi

  bash "$JOBS_BIN" clear --job-id "$JOB_ID" >/dev/null 2>&1 || true
  bash "$MODE_BIN" stop-local >/dev/null 2>&1 || true

  if [ "$exec_code" -ne 0 ]; then
    # Sidecar kept with the nonzero code: crash evidence for stale-sweep.
    printf '%s\t%s\t%s\t%s\n' "$exec_pid" "$start_ts" "$JOB_ID" "failed,$exec_code" >"$pidfile"
    bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: exec exited $exec_code" >/dev/null
    echo "queue-pump: exec failed for $ticket (exit $exec_code); blocked, continuing" >&2
    return 2
  fi

  bash "$QUEUE_BIN" finish --repo "$repo" --ticket "$ticket" >/dev/null
  rm -f "$pidfile"
  echo "queue-pump: done repo=$repo ticket=$ticket"
  return 0
}

main() {
  if ! mem_ok; then
    echo "queue-pump: low memory (<500MB available); parking the queue" >&2
    exit 0
  fi
  bash "$QUEUE_BIN" stale-sweep >/dev/null
  local done_count=0 next repo ticket rc
  while true; do
    if [ "$MAX" != "0" ] && [ "$done_count" -ge "$MAX" ]; then
      break
    fi
    if ! mem_ok; then
      echo "queue-pump: memory floor hit mid-drain; stopping" >&2
      break
    fi
    next="$(next_queued || true)"
    [ -n "$next" ] || { echo "queue-pump: queue drained (done: $done_count)"; break; }
    repo="${next%%$'\t'*}"
    ticket="${next#*$'\t'}"
    run_one "$repo" "$ticket" || rc=$?
    rc=${rc:-0}
    if [ "$rc" -eq 1 ]; then
      break
    fi
    if [ "$rc" -eq 0 ]; then
      done_count=$((done_count + 1))
    fi
    rc=0
  done
}

main
