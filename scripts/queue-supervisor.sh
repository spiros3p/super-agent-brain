#!/usr/bin/env bash
# Executor supervisor spawned by queue-pump.sh (under setsid) in place of the
# executor directly. Sole writer of the run sidecar: records its own pid
# before spawn, the executor pid after spawn, and the outcome itself, so the
# marker exists even if the pump dies mid-run (stale-sweep then finishes
# done,0 work or blocks failed,N work instead of re-running it). Every write
# is atomic (tmp + mv). Env in: QP_EXEC_BIN QP_PIDFILE QP_JOB_ID QP_BRIEF_FILE.
# Argv: the executor args (queue-pump's stored ARGS); the brief is appended.
set -u

[ -n "${QP_EXEC_BIN:-}" ] && [ -n "${QP_PIDFILE:-}" ] && [ -n "${QP_JOB_ID:-}" ] && [ -f "${QP_BRIEF_FILE:-}" ] \
  || { echo "queue-supervisor: missing QP_EXEC_BIN/QP_PIDFILE/QP_JOB_ID/QP_BRIEF_FILE" >&2; exit 64; }

# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/queue-lib.sh"

child=""
cstart=""

write_sidecar() { # <pid> <starttime> <marker-or-empty>
  local tmp="$QP_PIDFILE.tmp.$$"
  if [ -n "${3:-}" ]; then
    printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$QP_JOB_ID" "$3" >"$tmp"
  else
    printf '%s\t%s\t%s\n' "$1" "$2" "$QP_JOB_ID" >"$tmp"
  fi
  mv "$tmp" "$QP_PIDFILE"
}

# Record ourselves BEFORE spawning: if the pump dies in the spawn window the
# sidecar already pins a live pid, and no executor exists yet to orphan.
_line="$(proc_state_start "$$" 2>/dev/null || true)"
sup_start=""; [ -n "$_line" ] && sup_start="${_line##* }"
write_sidecar "$$" "$sup_start" ""

# A term aimed at this supervisor (or its group) must reach the executor
# tree: the executor runs in its own setsid group (below), so group-kill it.
on_term() {
  if [ -n "$child" ]; then
    if command -v setsid >/dev/null 2>&1; then
      kill -TERM -- "-$child" 2>/dev/null || kill "$child" 2>/dev/null || true
    else
      kill "$child" 2>/dev/null || true
    fi
    wait "$child" 2>/dev/null || true
    write_sidecar "$child" "$cstart" "failed,143"
  fi
  exit 143
}
trap on_term TERM INT

if command -v setsid >/dev/null 2>&1; then
  setsid bash "$QP_EXEC_BIN" "$@" -- "$(cat "$QP_BRIEF_FILE")" &
else
  bash "$QP_EXEC_BIN" "$@" -- "$(cat "$QP_BRIEF_FILE")" &
fi
child=$!
_line="$(proc_state_start "$child" 2>/dev/null || true)"
[ -n "$_line" ] && cstart="${_line##* }"
write_sidecar "$child" "$cstart" ""

wait "$child"
rc=$?
if [ "$rc" -eq 0 ]; then
  write_sidecar "$child" "$cstart" "done,0"
else
  write_sidecar "$child" "$cstart" "failed,$rc"
fi
exit "$rc"
