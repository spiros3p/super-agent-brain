#!/usr/bin/env bash
# shellcheck shell=bash
# pump-queue.sh - queue-reading helpers extracted from queue-pump.sh
# (seam-splits S5). Function bodies verbatim from entry.
# Sourced only by queue-pump.sh: function definitions, no exec side effects.
#
# Globals contract:
#   Read: STATE, QUEUE_BIN, QP_PARKED_SKIP, QP_TRIED_SKIP, BASH_VERSINFO (next_queued
#     skip maps maintained by entry main loop).
#   Written: ARGS (read_args fills the global array — the one deliberate
#     cross-boundary write; arg_value reads it back).
#   FDs touched: none.
#   External commands: bash "$QUEUE_BIN" list + tail + awk (next_queued);
#     queue_slug (queue-lib.sh) for payload paths; atomic write via
#     '$1.tmp.$$' + mv (write_sidecar_marker — no mktemp there).
#     Builtin printf throughout.

# Next queued ticket in drain order (reviews first, oldest first), skipping
# repos that already have a running row and tickets this process parked on
# a quota refusal (QP_PARKED_SKIP, M1c loop safety). Prints "<repo>\t<ticket>" or empty.
next_queued() {
  local skip="" _k
  if [ "${#QP_PARKED_SKIP[@]}" -gt 0 ]; then
    for _k in "${!QP_PARKED_SKIP[@]}"; do skip+="${_k}"$'\n'; done
  fi
  if [ "${#QP_TRIED_SKIP[@]}" -gt 0 ]; then
    for _k in "${!QP_TRIED_SKIP[@]}"; do skip+="${_k}"$'\n'; done
  fi
  bash "$QUEUE_BIN" list 2>/dev/null | tail -n +2 | awk -F'\t' -v skip="$skip" '
    BEGIN { nskip = split(skip, sk, "\n"); for (i = 1; i <= nskip; i++) if (sk[i] != "") parked[sk[i]] = 1 }
    $5 == "running" { busy[$1] = 1 }
    $5 == "queued" {
      key = $1 "\t" $2
      if (key in parked) next
      if (!($1 in seen)) { order[++n] = key; seen[$1] = 1 }
    }
    END { for (i = 1; i <= n; i++) { split(order[i], p, "\t"); if (!(p[1] in busy)) { print order[i]; exit 0 } } }
  '
}

brief_of() { # <repo> <ticket> -> brief path
  local f
  f="$STATE/queue/$(queue_slug "$1")__$2.brief"
  [ -f "$f" ] || { echo "queue-pump: ERROR: missing brief for repo $1 ticket $2 ($f)" >&2; return 1; }
  printf '%s' "$f"
}

read_args() { # <repo> <ticket> -> fills ARGS array; nonzero on missing/malformed
  ARGS=()
  local f line
  f="$STATE/queue/$(queue_slug "$1")__$2.args"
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
# queue/<slug>__<ticket>.running holds "child_pid<TAB>starttime<TAB>job_id"
# plus an optional outcome marker field. Removed on clean finish; a dead
# pump leaves it behind, which is exactly the evidence stale-sweep needs.
# queue-supervisor.sh is the sole sidecar writer (atomic tmp+mv, sequential
# in one process): it records itself pre-spawn, the executor pid after
# spawn, and done,0/failed,N itself, so the marker survives pump death. The
# pump writes only a fallback marker when the supervisor died unwritten.
exec_pidfile() { # <repo> <ticket> -> sidecar path
  printf '%s' "$STATE/queue/$(queue_slug "$1")__$2.running"
}

parked_file() { # <repo> <ticket> -> parked-reason path (repo-queue.sh park)
  printf '%s' "$STATE/queue/$(queue_slug "$1")__$2.parked"
}

write_sidecar_marker() { # <pidfile> <pid> <start> <job> <marker>: atomic (tmp+mv)
  local tmp="$1.tmp.$$"
  printf '%s\t%s\t%s\t%s\n' "$2" "$3" "$4" "$5" >"$tmp" && mv "$tmp" "$1"
}

pump_wait_n_supported() { # rc0 iff bash >= 5.1 (wait -n -p available)
  # wait -n exists since bash 4.3, but -p (pid capture) needs 5.1;
  # older bashes reject -p with EX_USAGE (rc2) and leave the pid empty.
  local _maj="${BASH_VERSINFO[0]:-0}" _min="${BASH_VERSINFO[1]:-0}"
  case "$_maj" in ''|*[!0-9]*) return 1 ;; esac
  case "$_min" in ''|*[!0-9]*) return 1 ;; esac
  [ "$_maj" -gt 5 ] || { [ "$_maj" -eq 5 ] && [ "$_min" -ge 1 ]; }
}
