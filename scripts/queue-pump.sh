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

# Payload files are namespaced by repo AND ticket (mirrors repo-queue.sh
# queue_slug): <repo with / replaced by __>__<ticket>.<brief|args|blocked>
# so two repos sharing a ticket name never overwrite each other.
queue_slug() { # <repo> -> slug with / replaced by __
  printf '%s' "$1" | sed 's|/|__|g'
}

args_of() { # <repo> <ticket> -> args line
  local f="$STATE/queue/$(queue_slug "$1")__$2.args"
  [ -f "$f" ] || { echo "queue-pump: ERROR: missing args for repo $1 ticket $2 ($f)" >&2; return 1; }
  cat "$f"
}

brief_of() { # <repo> <ticket> -> brief path
  local f="$STATE/queue/$(queue_slug "$1")__$2.brief"
  [ -f "$f" ] || { echo "queue-pump: ERROR: missing brief for repo $1 ticket $2 ($f)" >&2; return 1; }
  printf '%s' "$f"
}

run_one() { # <repo> <ticket> -> 0 done, 1 stop pump, 2 continue loop
  local repo="$1" ticket="$2" args brief
  args="$(args_of "$repo" "$ticket")" || { bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: missing args file" >/dev/null 2>&1 || true; return 2; }
  brief="$(brief_of "$repo" "$ticket")" || { bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: missing brief file" >/dev/null 2>&1 || true; return 2; }

  # Verify the recorded --dir is the main checkout for this repo before
  # running anything (a stale or cross-repo args file blocks instead of
  # executing in the wrong tree).
  local have_dir want_dir
  have_dir="$(awk '{ for (i = 1; i < NF; i++) if ($i == "--dir") print $(i+1) }' <<<"$args")"
  want_dir="$(bash "$MAIN_DIR_BIN" --root "$ROOT" --repo "$repo" 2>/dev/null || true)"
  if [ -z "$have_dir" ] || [ -z "$want_dir" ] || [ "$have_dir" != "$want_dir" ]; then
    bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: dir mismatch for repo $repo" >/dev/null 2>&1 || true
    return 2
  fi

  # shellcheck disable=SC2086
  if ! bash "$QUEUE_BIN" start --repo "$repo" --ticket "$ticket" --pid "$$"; then
    return 2 # repo busy (or lost race): skip this repo this pass
  fi

  # Guard re-run with the recorded args. Dirty tree or policy drift blocks.
  # shellcheck disable=SC2086
  if ! bash "$GUARD_BIN" $args; then
    bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: dispatch-guard re-run failed" >/dev/null
    return 2
  fi

  if ! bash "$MODE_BIN" ensure-local; then
    bash "$QUEUE_BIN" requeue --repo "$repo" --ticket "$ticket" >/dev/null
    echo "queue-pump: ensure-local failed; requeued $ticket, stopping" >&2
    return 1
  fi

  JOB_ID="queue-pump-$$-$(date +%s)"
  local lane
  lane="$(awk '{ for (i = 1; i < NF; i++) if ($i == "--lane") print $(i+1) }' <<<"$args")"
  if ! bash "$JOBS_BIN" record --job-id "$JOB_ID" --ticket "$ticket" --lane "${lane:-build}" --pid "$$" >/dev/null; then
    bash "$QUEUE_BIN" requeue --repo "$repo" --ticket "$ticket" >/dev/null
    echo "queue-pump: jobs record refused (second local); requeued $ticket, stopping" >&2
    return 1
  fi

  local exec_code=0
  # shellcheck disable=SC2086
  bash "$EXEC_BIN" $args -- "$(cat "$brief")" || exec_code=$?

  bash "$JOBS_BIN" clear --job-id "$JOB_ID" >/dev/null 2>&1 || true
  bash "$MODE_BIN" stop-local >/dev/null 2>&1 || true

  if [ "$exec_code" -ne 0 ]; then
    bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: exec exited $exec_code" >/dev/null
    echo "queue-pump: exec failed for $ticket (exit $exec_code); blocked, continuing" >&2
    return 2
  fi

  bash "$QUEUE_BIN" finish --repo "$repo" --ticket "$ticket" >/dev/null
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
