#!/usr/bin/env bash
# Per-repo dispatch queue. Zero-worktree rule (ADR-009): at most one running
# ticket per repo, in parallel across repos (no global cap, R2); enforced by
# the queue running row + opencode-exec.sh per-repo lock. This file is the waiting
# room, not the lock: `start` refuses when the repo already has a running row.
# State: ${REPO_QUEUE_STATE:-<root>/.opencode-exec}/repo-queue.tsv (flock-guarded)
#   columns: repo | ticket | lane | task-class | status | enqueued_epoch | updated_epoch | pid | pump_starttime
#   status in queued | running | done | blocked. Brief + args live at
#   queue/<repo_slug>__<ticket>.brief (raw multi-line brief) and
#   queue/<repo_slug>__<ticket>.args (one dispatch arg per line), where
#   repo_slug replaces every "/" with "__" so two repos sharing a ticket
#   name never overwrite each other (e.g. web-app/mobile ticket t1 ->
#   web-app__mobile__t1.brief). Blocked reasons live at
#   queue/<repo_slug>__<ticket>.blocked. Parked reasons (quota refusals,
#   M1c) live at queue/<repo_slug>__<ticket>.parked; a parked row is queued
#   again with brief/args kept and no .blocked file, so a later pump drain
#   retries it without a manual unblock.
# Reviews get priority: `list` prints review task-class rows first, then
# oldest-first; queue-pump.sh drains in that order.
# Usage:
#   repo-queue.sh enqueue --repo <r> --ticket <t> --lane <l> --task-class <c>
#     --dir <main-dir> [--owner-confirmation <text>] (--brief <text> | --brief-file <file>)
#     enqueue --owner-confirmation for HIGH briefs
#   repo-queue.sh start --repo <r> --ticket <t> --pid <pid>
#   repo-queue.sh finish --repo <r> --ticket <t>
#   repo-queue.sh block --repo <r> --ticket <t> [--reason <text>]
#   repo-queue.sh park --repo <r> --ticket <t> [--reason <text>]
#   repo-queue.sh requeue --repo <r> --ticket <t>
#   repo-queue.sh unblock --repo <r> --ticket <t>
#   repo-queue.sh stale-sweep
#   repo-queue.sh status [--repo <r>]
#   repo-queue.sh list [--repo <r>]
# Exit 64 on policy violation, 1 on internal error.
set -euo pipefail

fail() {
  echo "repo-queue: FAIL: $*" >&2
  exit 64
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
STATE="${REPO_QUEUE_STATE:-$ROOT/.opencode-exec}"
QFILE="$STATE/repo-queue.tsv"
QDIR="$STATE/queue"
HEADER="repo	ticket	lane	task-class	status	enqueued_epoch	updated_epoch	pid	pump_starttime"
MAIN_DIR_BIN="$ROOT/scripts/main-dir.sh"
# shellcheck disable=SC1091
. "$ROOT/scripts/queue-lib.sh"

TICKET_RE='^[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)*$'

usage() {
  cat <<EOF >&2
usage: $(basename "$0") enqueue --repo <r> --ticket <t> --lane <l> --task-class <c> --dir <main-dir> (--brief <text> | --brief-file <file>)
       $(basename "$0") start --repo <r> --ticket <t> --pid <pid>
       $(basename "$0") finish --repo <r> --ticket <t>
       $(basename "$0") block --repo <r> --ticket <t> [--reason <text>]
       $(basename "$0") park --repo <r> --ticket <t> [--reason <text>]
       $(basename "$0") requeue --repo <r> --ticket <t>
       $(basename "$0") unblock --repo <r> --ticket <t>
       $(basename "$0") stale-sweep
       $(basename "$0") status [--repo <r>]
       $(basename "$0") list [--repo <r>]
EOF
}

need_cmd() { command -v "$1" >/dev/null 2>&1 || { echo "repo-queue: ERROR: missing $1" >&2; exit 1; }; }

ensure_state() {
  mkdir -p "$STATE" "$QDIR"
  if [ ! -f "$QFILE" ]; then
    printf '%s\n' "$HEADER" >"$QFILE"
  elif [ "$(head -n 1 "$QFILE")" != "$HEADER" ]; then
    # Migrate a pre-pump_starttime header under the queue lock (held for the
    # whole command): rows keep their fields, only line 1 is rewritten.
    local htmp="$QFILE.header.$$"
    { printf '%s\n' "$HEADER"; tail -n +2 "$QFILE"; } >"$htmp" && mv "$htmp" "$QFILE"
  fi
}

check_lane() {
  case "${1:-}" in
    *[$'\t\n']*|"") fail "bad lane: ${1:-<empty>}" ;;
  esac
}

check_task_class() {
  case "${1:-}" in
    build|fix|config|vendor|docs|ci|test|research|review|platform|architecture|planning|design|unknown) ;;
    *) fail "--task-class must be one of build|fix|config|vendor|docs|ci|test|research|review|platform|architecture|planning|design|unknown: ${1:-<empty>}" ;;
  esac
}

# queue_slug() lives in queue-lib.sh (shared with queue-pump.sh).

queue_prefix() { # <repo> <ticket> -> <qdir>/<slug>__<ticket>
  printf '%s/%s__%s' "$QDIR" "$(queue_slug "$1")" "$2"
}

remove_blocked_file() { # <repo> <ticket>
  rm -f "$(queue_prefix "$1" "$2").blocked"
}

remove_parked_file() { # <repo> <ticket>
  rm -f "$(queue_prefix "$1" "$2").parked"
}

remove_unblocked_file() { # <repo> <ticket>
  rm -f "$(queue_prefix "$1" "$2").unblocked"
}

write_unblock_marker() { # <repo> <ticket>: manual-retry timestamp; pump-prepare E3 counting window starts after it
  local now iso
  now="$(date +%s)"
  iso="$(date -u -d "@$now" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)"
  { printf 'ts_epoch=%s\n' "$now"; printf 'ts_iso=%s\n' "$iso"; } >"$(queue_prefix "$1" "$2").unblocked"
}

# Row helpers run with the lock held. TSV has no header in data ops.
row_status() { # <repo> <ticket> -> status or empty
  awk -F'\t' -v r="$1" -v t="$2" 'NR > 1 && $1 == r && $2 == t { print $5; exit 0 }' "$QFILE"
}

repo_running() { # <repo> -> ticket or empty
  awk -F'\t' -v r="$1" 'NR > 1 && $1 == r && $5 == "running" { print $2; exit 0 }' "$QFILE"
}

rewrite_status() { # <repo> <ticket> <new-status> <pid> [<pump-starttime>]
  local r="$1" t="$2" s="$3" p="$4" ps="${5:--}" now tmp
  now="$(date +%s)"
  tmp="$QFILE.rewrite.$$"
  awk -F'\t' -v r="$r" -v t="$t" -v s="$s" -v p="$p" -v ps="$ps" -v now="$now" \
    'BEGIN { OFS="\t" } NR == 1 { print; next } { if ($1 == r && $2 == t) { $5 = s; $7 = now; $8 = p; $9 = ps } print }' \
    "$QFILE" >"$tmp"
  mv "$tmp" "$QFILE"
}

delete_row() { # <repo> <ticket>
  local tmp="$QFILE.del.$$"
  awk -F'\t' -v r="$1" -v t="$2" 'NR == 1 || !($1 == r && $2 == t)' "$QFILE" >"$tmp"
  mv "$tmp" "$QFILE"
}

cmd_enqueue() {
  local repo="" ticket="" lane="" tclass="" dir="" brief="" brief_file="" owner_confirmation=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo) repo="${2:?--repo needs a value}"; shift 2 ;;
      --ticket) ticket="${2:?--ticket needs a value}"; shift 2 ;;
      --lane) lane="${2:?--lane needs a value}"; shift 2 ;;
      --task-class) tclass="${2:?--task-class needs a value}"; shift 2 ;;
      --dir) dir="${2:?--dir needs a value}"; shift 2 ;;
      --owner-confirmation) owner_confirmation="${2:?--owner-confirmation needs a value}"; shift 2 ;;
      --brief) brief="${2:?--brief needs a value}"; shift 2 ;;
      --brief-file) brief_file="${2:?--brief-file needs a value}"; shift 2 ;;
      -h|--help) usage; exit 64 ;;
      -*) fail "unknown flag $1" ;;
      *) fail "unexpected arg $1" ;;
    esac
  done
  [ -n "$repo" ] || fail "--repo is required"
  [ -n "$ticket" ] || fail "--ticket is required"
  [ -n "$lane" ] || fail "--lane is required"
  [ -n "$tclass" ] || fail "--task-class is required"
  [ -n "$dir" ] || fail "--dir is required"
  [[ "$ticket" =~ $TICKET_RE ]] || fail "ticket must be kebab-case, dots allowed for versions: $ticket"
  check_lane "$lane"
  check_task_class "$tclass"
  case "$owner_confirmation" in
    *[$'\t\r\n']*) fail "--owner-confirmation must not contain tab, CR, or newline" ;;
  esac
  [ -n "$brief" ] || [ -n "$brief_file" ] || fail "need --brief <text> or --brief-file <file>"
  [ -z "$brief" ] || [ -z "$brief_file" ] || fail "refusing --brief with --brief-file: pick one"
  if [ -n "$brief_file" ]; then
    [ -f "$brief_file" ] || fail "no such brief file: $brief_file"
    brief="$(cat "$brief_file")"
    [ -n "$brief" ] || fail "empty brief file: $brief_file"
  fi
  # --dir must be the repo main checkout (or platform root for repo platform).
  REAL_DIR="$("$MAIN_DIR_BIN" --root "$ROOT" --dir "$dir")" || exit 64
  WANT_DIR="$("$MAIN_DIR_BIN" --root "$ROOT" --repo "$repo")" || exit 64
  [ "$REAL_DIR" = "$WANT_DIR" ] || fail "--dir $REAL_DIR is not the main dir for repo $repo (want: $WANT_DIR)"
  ensure_state
  local st
  st="$(row_status "$repo" "$ticket")"
  case "$st" in
    queued|running|blocked) fail "ticket $ticket already $st for repo $repo (finish, block, or requeue first)" ;;
    done) delete_row "$repo" "$ticket"; remove_blocked_file "$repo" "$ticket"; remove_parked_file "$repo" "$ticket"; remove_unblocked_file "$repo" "$ticket" ;; # re-enqueue replaces finished history
    "") ;;
    *) fail "internal: bad status [$st]" ;;
  esac
  local now prefix
  now="$(date +%s)"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$repo" "$ticket" "$lane" "$tclass" "queued" "$now" "$now" "-" "-" >>"$QFILE"
  prefix="$(queue_prefix "$repo" "$ticket")"
  printf '%s' "$brief" >"$prefix.brief"
  # One arg per line (no shell quoting/word-splitting): queue-pump.sh reads
  # this with mapfile into an argv array, so paths with spaces survive.
  printf '%s\n' "--lane" "$lane" "--ticket" "$ticket" "--task-class" "$tclass" "--dir" "$REAL_DIR" >"$prefix.args"
  if [ -n "$owner_confirmation" ]; then
    printf '%s\n' "--owner-confirmation" "$owner_confirmation" >>"$prefix.args"
  fi
  echo "repo-queue: enqueued repo=$repo ticket=$ticket lane=$lane task_class=$tclass"
}

cmd_start() {
  local repo="" ticket="" pid="" pid_given=0 pstart="-"
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo) repo="${2:?--repo needs a value}"; shift 2 ;;
      --ticket) ticket="${2:?--ticket needs a value}"; shift 2 ;;
      --pid) pid="${2:?--pid needs a value}"; pid_given=1; shift 2 ;;
      --pump-starttime) pstart="${2:?--pump-starttime needs a value}"; shift 2 ;;
      -h|--help) usage; exit 64 ;;
      -*) fail "unknown flag $1" ;;
      *) fail "unexpected arg $1" ;;
    esac
  done
  [ -n "$repo" ] || fail "--repo is required"
  [ -n "$ticket" ] || fail "--ticket is required"
  [ "$pid_given" = "1" ] || fail "--pid is required (pass an explicit positive pid; never default to \$PPID)"
  case "$pid" in
    -|"") fail "--pid must be numeric: $pid" ;;
  esac
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] || fail "--pid must be numeric: $pid"
  if [ "$pstart" != "-" ]; then
    [[ "$pstart" =~ ^[0-9]+$ ]] || fail "--pump-starttime must be numeric or '-': $pstart"
  fi
  ensure_state
  local st busy
  st="$(row_status "$repo" "$ticket")"
  [ "$st" = "queued" ] || fail "cannot start ticket $ticket for repo $repo (status: ${st:-missing}; need queued)"
  busy="$(repo_running "$repo")"
  [ -z "$busy" ] || fail "repo $repo already running ticket $busy; start waits until it finishes"
  rewrite_status "$repo" "$ticket" "running" "$pid" "$pstart"
  echo "repo-queue: started repo=$repo ticket=$ticket pid=$pid"
}

cmd_finish() {
  local repo="" ticket=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo) repo="${2:?--repo needs a value}"; shift 2 ;;
      --ticket) ticket="${2:?--ticket needs a value}"; shift 2 ;;
      -h|--help) usage; exit 64 ;;
      -*) fail "unknown flag $1" ;;
      *) fail "unexpected arg $1" ;;
    esac
  done
  [ -n "$repo" ] || fail "--repo is required"
  [ -n "$ticket" ] || fail "--ticket is required"
  ensure_state
  local st
  st="$(row_status "$repo" "$ticket")"
  case "$st" in
    running|blocked) ;;
    *) fail "cannot finish ticket $ticket for repo $repo (status: ${st:-missing}; need running|blocked)" ;;
  esac
  rewrite_status "$repo" "$ticket" "done" "-"
  rm -f "$(queue_prefix "$repo" "$ticket").brief" "$(queue_prefix "$repo" "$ticket").args"
  remove_blocked_file "$repo" "$ticket"
  remove_parked_file "$repo" "$ticket"
  echo "repo-queue: finished repo=$repo ticket=$ticket"
}

cmd_block() {
  local repo="" ticket="" reason=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo) repo="${2:?--repo needs a value}"; shift 2 ;;
      --ticket) ticket="${2:?--ticket needs a value}"; shift 2 ;;
      --reason) reason="${2:?--reason needs a value}"; shift 2 ;;
      -h|--help) usage; exit 64 ;;
      -*) fail "unknown flag $1" ;;
      *) fail "unexpected arg $1" ;;
    esac
  done
  [ -n "$repo" ] || fail "--repo is required"
  [ -n "$ticket" ] || fail "--ticket is required"
  case "$reason" in *$'\t'*|*$'\n'*) fail "--reason must not contain tabs or newlines" ;; esac
  ensure_state
  local st
  st="$(row_status "$repo" "$ticket")"
  case "$st" in
    queued|running) ;;
    *) fail "cannot block ticket $ticket for repo $repo (status: ${st:-missing}; need queued|running)" ;;
  esac
  rewrite_status "$repo" "$ticket" "blocked" "-"
  remove_parked_file "$repo" "$ticket"
  [ -z "$reason" ] || printf '%s\n' "$reason" >"$(queue_prefix "$repo" "$ticket").blocked"
  echo "repo-queue: blocked repo=$repo ticket=$ticket${reason:+ reason=$reason}"
}

cmd_park() {
  local repo="" ticket="" reason=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo) repo="${2:?--repo needs a value}"; shift 2 ;;
      --ticket) ticket="${2:?--ticket needs a value}"; shift 2 ;;
      --reason) reason="${2:?--reason needs a value}"; shift 2 ;;
      -h|--help) usage; exit 64 ;;
      -*) fail "unknown flag $1" ;;
      *) fail "unexpected arg $1" ;;
    esac
  done
  [ -n "$repo" ] || fail "--repo is required"
  [ -n "$ticket" ] || fail "--ticket is required"
  case "$reason" in *$'\t'*|*$'\n'*) fail "--reason must not contain tabs or newlines" ;; esac
  ensure_state
  local st
  st="$(row_status "$repo" "$ticket")"
  case "$st" in
    queued|running) ;;
    *) fail "cannot park ticket $ticket for repo $repo (status: ${st:-missing}; need queued|running)" ;;
  esac
  # Pairing (M1c): queue-pump.sh parks only on a dispatch-guard quota
  # refusal (exit 64, FAIL line starting 'dispatch-guard: FAIL: quota ' in
  # dispatch-guard.sh). park itself never writes .blocked: the row goes
  # back to queued with brief/args kept, the .running sidecar is dropped,
  # and the reason + timestamps land in the .parked file for the next drain.
  rewrite_status "$repo" "$ticket" "queued" "-"
  rm -f "$(queue_prefix "$repo" "$ticket").running"
  local now iso
  now="$(date +%s)"
  iso="$(date -u -d "@$now" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)"
  {
    [ -z "$reason" ] || printf '%s\n' "$reason"
    printf 'ts_epoch=%s\n' "$now"
    printf 'ts_iso=%s\n' "$iso"
  } >"$(queue_prefix "$repo" "$ticket").parked"
  echo "repo-queue: parked repo=$repo ticket=$ticket${reason:+ reason=$reason}"
}

cmd_requeue() {
  local repo="" ticket=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo) repo="${2:?--repo needs a value}"; shift 2 ;;
      --ticket) ticket="${2:?--ticket needs a value}"; shift 2 ;;
      -h|--help) usage; exit 64 ;;
      -*) fail "unknown flag $1" ;;
      *) fail "unexpected arg $1" ;;
    esac
  done
  [ -n "$repo" ] || fail "--repo is required"
  [ -n "$ticket" ] || fail "--ticket is required"
  ensure_state
  local st
  st="$(row_status "$repo" "$ticket")"
  case "$st" in
    running|blocked) ;;
    *) fail "cannot requeue ticket $ticket for repo $repo (status: ${st:-missing}; need running|blocked)" ;;
  esac
  rewrite_status "$repo" "$ticket" "queued" "-"
  remove_blocked_file "$repo" "$ticket"
  write_unblock_marker "$repo" "$ticket"
  echo "repo-queue: requeued repo=$repo ticket=$ticket"
}

cmd_unblock() {
  local repo="" ticket=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo) repo="${2:?--repo needs a value}"; shift 2 ;;
      --ticket) ticket="${2:?--ticket needs a value}"; shift 2 ;;
      -h|--help) usage; exit 64 ;;
      -*) fail "unknown flag $1" ;;
      *) fail "unexpected arg $1" ;;
    esac
  done
  [ -n "$repo" ] || fail "--repo is required"
  [ -n "$ticket" ] || fail "--ticket is required"
  ensure_state
  local st
  st="$(row_status "$repo" "$ticket")"
  [ "$st" = "blocked" ] || fail "cannot unblock ticket $ticket for repo $repo (status: ${st:-missing}; need blocked)"
  rewrite_status "$repo" "$ticket" "queued" "-"
  remove_blocked_file "$repo" "$ticket"
  write_unblock_marker "$repo" "$ticket"
  echo "repo-queue: unblocked repo=$repo ticket=$ticket"
}

cmd_stale_sweep() {
  [ "$#" -eq 0 ] || fail "stale-sweep takes no flags"
  ensure_state
  local swept=0 r t p ps pump_alive pstate
  while IFS=$'\t' read -r r t _lane _class s _enq _upd p ps; do
    [ -n "${r:-}" ] || continue
    [ "$s" = "running" ] || continue
    # Pump liveness: pin the pump pid to its recorded starttime when present
    # (a recycled PID must not keep a dead pump's row running forever);
    # legacy rows without one fall back to zombie-aware kill -0.
    pump_alive=0
    if [ -n "${p:-}" ] && [ "$p" != "-" ]; then
      if [ -n "${ps:-}" ] && [ "$ps" != "-" ]; then
        if pid_alive "$p" "$ps"; then pump_alive=1; fi
      elif kill -0 "$p" 2>/dev/null; then
        pstate="$(proc_state_start "$p" 2>/dev/null | cut -d' ' -f1 || true)"
        [ -n "$pstate" ] && [ "$pstate" != "Z" ] && pump_alive=1
      fi
    fi
    if [ "$pump_alive" = "0" ]; then
      # Pump PID is dead — but that alone is NOT proof the executor died
      # (audit #11): queue-pump spawns the executor as a child and can be
      # killed while the child keeps running. Requeue ONLY when both:
      #   1. no live executor child (sidecar pid pinned to /proc starttime),
      #   2. no active job-ledger row (would refuse a second local anyway).
      # Otherwise leave the row running: a live executor keeps its claim.
      local pidfile cp cs cj _cresult active_jobs jobs_bin jpids jpid jstate
      pidfile="$QDIR/$(queue_slug "$r")__$t.running"
      cp=""; cs=""; cj=""
      if [ -f "$pidfile" ]; then
        # 4th field (outcome marker) into a discard var: bare `read a b c`
        # puts "<c>\t<marker>" into c and breaks the job_id clear below.
        IFS=$'\t' read -r cp cs cj _cresult <"$pidfile" || true
      fi
      if [ -n "$cp" ] && pid_alive "$cp" "$cs"; then
        echo "repo-queue: sweep skip repo=$r ticket=$t (executor pid=$cp alive after pump death)" >&2
        continue
      fi
      # Child gone: a recorded outcome blocks the row for inspection (never
      # re-run finished work, never finish without critics). Reap its job
      # row first so the next pump can record; jobs list prunes dead-pid
      # rows itself.
      if [ -f "$pidfile" ] && [ -n "$cj" ] && [ -x "$ROOT/scripts/orchestrator-jobs.sh" ]; then
        bash "$ROOT/scripts/orchestrator-jobs.sh" clear --job-id "$cj" >/dev/null 2>&1 || true
      fi
      if [ -f "$pidfile" ]; then
        local result=""
        result="$(cut -f4 "$pidfile" 2>/dev/null || true)"
        if [ "$result" = "done,0" ]; then
          # Fail closed: the pump never ran its post-run critics for this
          # run, so a swept done,0 must not finish the row. Block it with
          # payloads kept (blocked semantics: inspect, then finish).
          rewrite_status "$r" "$t" "blocked" "-"
          printf '%s\n' "swept done,0; post-run critics not run; inspect then finish" >"$(queue_prefix "$r" "$t").blocked"
          rm -f "$pidfile"
          echo "repo-queue: sweep blocked repo=$r ticket=$t (swept done,0; post-run critics not run)" >&2
          continue
        fi
        case "$result" in
          failed,*)
            # Recorded failure (supervisor marker): block like the live pump
            # path instead of re-running known-failed work. Sidecar kept as
            # crash evidence; a human unblocks after inspecting.
            rewrite_status "$r" "$t" "blocked" "-"
            printf '%s\n' "sweep: executor $result recorded before pump death" >"$(queue_prefix "$r" "$t").blocked"
            echo "repo-queue: sweep blocked repo=$r ticket=$t (executor $result after pump death)" >&2
            continue
            ;;
        esac
      fi
      # Scoped liveness: only THIS ticket's job (sidecar job_id, else any
      # ledger row for this ticket) blocks the sweep — an unrelated stale
      # row must not wedge every dead-pump ticket forever. A row blocks
      # only when its pid is truly alive (kill -0 AND not a zombie; the
      # ledger's own prune only knows kill -0).
      jobs_bin="$ROOT/scripts/orchestrator-jobs.sh"
      jpids=""
      if [ -x "$jobs_bin" ]; then
        jpids="$(bash "$jobs_bin" list 2>/dev/null | tail -n +2 | awk -F'\t' -v j="$cj" -v t="$t" 'NF >= 4 && (j != "" ? $1 == j : $2 == t) { print $4 }' || true)"
      fi
      active_jobs=""
      for jpid in $jpids; do
        case "$jpid" in ''|*[!0-9]*) continue ;; esac
        if kill -0 "$jpid" 2>/dev/null; then
          jstate="$(proc_state_start "$jpid" 2>/dev/null | cut -d' ' -f1 || true)"
          if [ -n "$jstate" ] && [ "$jstate" != "Z" ]; then active_jobs="$jpid"; fi
        fi
      done
      if [ -n "$active_jobs" ]; then
        echo "repo-queue: sweep skip repo=$r ticket=$t (active local executor job pid=$active_jobs present)" >&2
        continue
      fi
      rewrite_status "$r" "$t" "queued" "-"
      rm -f "$pidfile"
      echo "repo-queue: swept stale repo=$r ticket=$t pid=${p:--}" >&2
      swept=$((swept + 1))
    fi
  done < <(tail -n +2 "$QFILE")
  echo "repo-queue: stale-sweep done (requeued: $swept)"
}

cmd_status() {
  local repo=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo) repo="${2:?--repo needs a value}"; shift 2 ;;
      -h|--help) usage; exit 64 ;;
      -*) fail "unknown flag $1" ;;
      *) fail "unexpected arg $1" ;;
    esac
  done
  ensure_state
  if [ -n "$repo" ]; then
    awk -F'\t' -v r="$repo" 'NR > 1 && $1 == r { q+=($5=="queued"); u+=($5=="running"); b+=($5=="blocked"); d+=($5=="done") } END { printf "repo-queue: status repo=%s queued=%d running=%d blocked=%d done=%d\n", r, q+0, u+0, b+0, d+0 }' "$QFILE"
  else
    awk -F'\t' 'NR > 1 { q+=($5=="queued"); u+=($5=="running"); b+=($5=="blocked"); d+=($5=="done") } END { printf "repo-queue: status queued=%d running=%d blocked=%d done=%d\n", q+0, u+0, b+0, d+0 }' "$QFILE"
  fi
}

cmd_list() {
  local repo=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo) repo="${2:?--repo needs a value}"; shift 2 ;;
      -h|--help) usage; exit 64 ;;
      -*) fail "unknown flag $1" ;;
      *) fail "unexpected arg $1" ;;
    esac
  done
  ensure_state
  # Reviews first, then oldest-first. Sort key prepended, stripped after.
  {
    if [ -n "$repo" ]; then
      awk -F'\t' -v r="$repo" 'NR > 1 && $1 == r { k=($4=="review" ? 0 : 1); printf "%d\t%s\t%s\n", k, $6, $0 }' "$QFILE"
    else
      awk -F'\t' 'NR > 1 && $1 != "" { k=($4=="review" ? 0 : 1); printf "%d\t%s\t%s\n", k, $6, $0 }' "$QFILE"
    fi
  } | sort -t$'\t' -k1,1n -k2,2n | cut -f3- | {
    printf '%s\n' "$HEADER"
    cat
  }
}

[ "$#" -ge 1 ] || { usage; exit 64; }
CMD="$1"; shift
need_cmd flock

# Queue lock held for mark transitions only, never across exec. Blocking flock:
# transitions are short; the pump never holds this lock while an executor runs.
mkdir -p "$STATE" || { echo "repo-queue: ERROR: cannot create $STATE" >&2; exit 1; }
exec {QUEUE_LOCK_FD}>"$STATE/queue.lock" || { echo "repo-queue: ERROR: cannot open $STATE/queue.lock" >&2; exit 1; }
flock "$QUEUE_LOCK_FD" || { echo "repo-queue: ERROR: cannot lock $STATE/queue.lock" >&2; exit 1; }

case "$CMD" in
  enqueue) cmd_enqueue "$@" ;;
  start) cmd_start "$@" ;;
  finish) cmd_finish "$@" ;;
  block) cmd_block "$@" ;;
  park) cmd_park "$@" ;;
  requeue) cmd_requeue "$@" ;;
  unblock) cmd_unblock "$@" ;;
  stale-sweep) cmd_stale_sweep "$@" ;;
  status) cmd_status "$@" ;;
  list) cmd_list "$@" ;;
  -h|--help|help) usage; exit 64 ;;
  *) fail "unknown command $CMD" ;;
esac
