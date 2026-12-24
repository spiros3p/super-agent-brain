#!/usr/bin/env bash
# Shared queue helpers, sourced by repo-queue.sh and queue-pump.sh.
# Sourcing must stay side-effect free (function definitions only): both
# writers derive payload paths from queue_slug, so the rule lives once.

# Payload file prefix: queue/<repo_slug>__<ticket> where repo_slug replaces
# every "/" with "__" so two repos sharing a ticket name never collide.
queue_slug() { # <repo> -> slug with / replaced by __
  printf '%s' "$1" | sed 's|/|__|g'
}

# /proc/<pid>/stat -> "<state> <starttime>" (fields 3 and 22). The (comm)
# field may contain spaces/parens, so whitespace field indexing shifts:
# parse only the tokens after the LAST ") " (state is token 1 of the rest,
# starttime token 20). Nonzero when the stat line is missing/short.
proc_state_start() { # <pid>
  local stat rest
  stat="$(cat "/proc/$1/stat" 2>/dev/null)" || return 1
  rest="${stat##*) }"
  # Word-splitting intentional: the rest is fixed numeric tokens.
  # shellcheck disable=SC2206
  local -a parts=($rest)
  [ "${#parts[@]}" -ge 20 ] || return 1
  printf '%s %s\n' "${parts[0]}" "${parts[19]}"
}

# Process liveness pinned to a Linux /proc starttime, not just kill -0:
# a dead pid's number can be recycled by an unrelated process. pid_alive
# <pid> <starttime-field22> -> 0 only when /proc/<pid> exists AND still
# reports the recorded starttime (absent starttime means unknown -> dead).
pid_alive() {
  local pid="${1:-}" start="${2:-}"
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
  [ -n "$start" ] || return 1
  [ -r "/proc/$pid/stat" ] || return 1
  local cur state
  # state (field 3) Z = zombie: dead even though /proc still has an entry
  # (an orphaned child can linger as a zombie until PID 1 reaps it).
  read -r state cur <<<"$(proc_state_start "$pid" 2>/dev/null || true)"
  [ "$state" != "Z" ] && [ -n "$cur" ] && [ "$cur" = "$start" ]
}
