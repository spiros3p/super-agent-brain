#!/usr/bin/env bash
# Cron entrypoint that drains scripts/repo-queue.sh, one ticket at a time.
# Zero-worktree rule (ADR-009): executors run in the repo main checkout on
# branch opencode/<ticket>; the wrapper (opencode-exec.sh) fetches +
# safe-attaches before exec. Per ready repo, in order: repo-queue start,
# dispatch-guard re-run, executor-mode ensure-local, orchestrator-jobs record,
# the recorded dispatch (opencode-exec.sh with the stored brief), then
# orchestrator-jobs clear + queue finish + executor-mode stop-local.
# Fail closed at every step (guard/exec failure blocks the ticket; infra
# failure requeues and stops the pump). Post-run critics stop exit-0 runs claiming done with no landed work.
# A guard re-run quota (M1c) or token-scope (G4) refusal parks the ticket
# back to queued instead of blocking it, and this drain skips it thereafter
# (see run_one).
# The queue lock is held for mark
# transitions only, never across exec. Pickup-only: the pump never invents
# scope, it only runs what enqueue stored.
# Singleton: a non-blocking flock on queue-pump.lock; a second pump exits 0.
# Memory floor (ROUTING.md): under 500MB available stops the whole pump.
# State rule (single rule): the pump's resolved STATE (--state or
# REPO_QUEUE_STATE or <root>/.opencode-exec) is always exported as
# OPENCODE_EXEC_STATE, so launched executors, stuck scans, and dispatch
# evidence all land in the same state dir.
# Usage: queue-pump.sh [--state <dir>] [--root <dir>] [--max <n>]
# Exit 0 when the queue is drained or parked; 64 on policy refusal; 1 on error.
# pre_dispatch (stuck check), post_run (critics/outcome) hook points live here (see ORCHESTRATOR.md §Lifecycle hooks).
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
MAIN_DIR_BIN="$ROOT/scripts/main-dir.sh"
STUCK_BIN="$ROOT/scripts/stuck-detect.sh"
# shellcheck disable=SC1091
. "$ROOT/scripts/queue-lib.sh"

# Tickets parked by THIS pump process on a quota refusal (M1c):
# "repo<TAB>ticket" -> 1. next_queued() excludes them so a parked row
# (back to queued) is never re-picked in the same drain (loop safety);
# the next pump process retries them fresh.
declare -A QP_PARKED_SKIP=()

for b in "$QUEUE_BIN" "$GUARD_BIN" "$EXEC_BIN" "$SUP_BIN" "$MODE_BIN" "$JOBS_BIN" "$STUCK_BIN"; do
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
  case "$avail" in
    ''|*[!0-9]*)
      echo "queue-pump: WARN free -m unavailable or invalid" >&2
      return 1 ;;
  esac
  if [ "$avail" -lt 500 ]; then
    echo "queue-pump: WARN low memory (${avail}MB available < 500MB)" >&2
    return 1
  fi
  return 0
}

# Next queued ticket in drain order (reviews first, oldest first), skipping
# repos that already have a running row and tickets this process parked on
# a quota refusal (QP_PARKED_SKIP, M1c loop safety). Prints "<repo>\t<ticket>" or empty.
next_queued() {
  local skip="" _k
  if [ "${#QP_PARKED_SKIP[@]}" -gt 0 ]; then
    for _k in "${!QP_PARKED_SKIP[@]}"; do skip+="${_k}"$'\n'; done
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

# Payload files are namespaced by repo AND ticket via queue_slug()
# (queue-lib.sh, shared with repo-queue.sh):
# <repo with / replaced by __>__<ticket>.<brief|args|blocked> so two repos
# sharing a ticket name never overwrite each other.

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
  local owner_confirmation=""
  owner_confirmation="$(arg_value --owner-confirmation)"

  # Pin the pump pid to its /proc starttime in the queue row: stale-sweep
  # must not trust a bare kill -0 (a recycled PID would keep a dead pump's
  # row "running" forever).
  local pump_pstart="-" _psline=""
  _psline="$(proc_state_start "$$" 2>/dev/null || true)"
  [ -n "$_psline" ] && pump_pstart="${_psline##* }"
  if ! bash "$QUEUE_BIN" start --repo "$repo" --ticket "$ticket" --pid "$$" --pump-starttime "$pump_pstart"; then
    return 2 # repo busy (or lost race): skip this repo this pass
  fi

  # Guard re-run with the recorded args. Dirty tree or policy drift blocks.
  # Pairing (M1c, extended G4): dispatch-guard.sh quota refusals exit 64
  # with a FAIL line starting 'dispatch-guard: FAIL: quota ' (stale
  # snapshot, warn-flagship and crit demote hints — all M1b fail() calls),
  # and token-scope refusals exit 64 with a FAIL line starting
  # 'dispatch-guard: FAIL: token-scope ' (fresh FAIL verdict, G4 fail()
  # call). Only those tokens together with exit 64 park; every other guard
  # failure keeps the block path below.
  local guard_err_file guard_rc=0 guard_quota_line="" guard_park_label="quota"
  guard_err_file="$(mktemp "${TMPDIR:-/tmp}/queue-pump-guard.XXXXXX")"
  bash "$GUARD_BIN" "${ARGS[@]}" 2>"$guard_err_file" || guard_rc=$?
  if [ -s "$guard_err_file" ]; then cat "$guard_err_file" >&2; fi
  if [ "$guard_rc" -ne 0 ]; then
    guard_quota_line="$(grep -E '^dispatch-guard: FAIL: (quota|token-scope) ' "$guard_err_file" | head -n 1 || true)"
    case "$guard_quota_line" in
      *": FAIL: token-scope "*) guard_park_label="token-scope" ;;
    esac
  fi
  rm -f "$guard_err_file"
  if [ "$guard_rc" -ne 0 ]; then
    if [ "$guard_rc" -eq 64 ] && [ -n "$guard_quota_line" ]; then
      if bash "$QUEUE_BIN" park --repo "$repo" --ticket "$ticket" --reason "$guard_quota_line" >/dev/null; then
        QP_PARKED_SKIP["$repo"$'\t'"$ticket"]=1
        echo "queue-pump: parked $ticket ($guard_park_label): $guard_quota_line; continuing" >&2
        return 2
      fi
      echo "queue-pump: WARN park failed for $ticket ($guard_park_label refusal): $guard_quota_line; blocking" >&2
    fi
    bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: dispatch-guard re-run failed" >/dev/null
    return 2
  fi

  # Guard passed: clear any park marker from an earlier quota refusal
  # before dispatch proceeds (the ticket is being retried for real now).
  rm -f "$(parked_file "$repo" "$ticket")"

  # Stuck-loop detection over dispatch evidence: a ticket+lane pair
  # repeated in the recent window blocks instead of re-dispatching.
  # Detector errors (exit 2) log to stderr only; they must not strand
  # the queue.
  local stuck_out="" stuck_rc=0 stuck_line=""
  stuck_out="$(bash "$STUCK_BIN" "$STATE/dispatch-log.tsv")" || stuck_rc=$?
  if [ "$stuck_rc" -eq 1 ]; then
    if printf '%s\n' "$stuck_out" | grep -qF "STUCK ticket=$ticket lane=$lane "; then
      stuck_line="$(printf '%s\n' "$stuck_out" | grep -F "STUCK ticket=$ticket lane=$lane " | head -n 1)"
      bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: stuck loop detected for $ticket $stuck_line" >/dev/null
      echo "queue-pump: stuck loop detected for $ticket; blocked, continuing" >&2
      printf '%s\n' "$stuck_out" >&2
      return 2
    fi
    echo "queue-pump: stuck pair(s) for other ticket+lane present; draining $ticket anyway" >&2
    printf '%s\n' "$stuck_out" >&2
  elif [ "$stuck_rc" -ne 0 ]; then
    echo "queue-pump: stuck-detect exited $stuck_rc; proceeding" >&2
  fi

  if ! bash "$MODE_BIN" ensure-local; then
    bash "$QUEUE_BIN" requeue --repo "$repo" --ticket "$ticket" >/dev/null
    echo "queue-pump: ensure-local failed; requeued $ticket, stopping" >&2
    return 1
  fi

  # Record the ticket-branch tip BEFORE spawning: the post-run critic must
  # prove THIS run moved it (a reused branch's old commits must not pass a
  # no-op run on whole-history evidence alone).
  local tip_before="ABSENT"
  tip_before="$(git -C "$have_dir" rev-parse --verify --quiet "refs/heads/opencode/$ticket^{commit}" 2>/dev/null || true)"
  [ -n "$tip_before" ] || tip_before="ABSENT"

  # Spawn the executor FIRST so the ledger records the real child PID + its
  # /proc starttime (never the pump's own $$): stale-sweep requeueing a live
  # executor was the audit-#11 double-run window. If the pump dies here, the
  # child still runs and the sidecar + job row keep the ticket un-sweepable.
  local exec_pid start_ts pidfile exec_code=0 JOB_ID
  JOB_ID="queue-pump-$$-$(date +%s)"
  # Sidecar path computed BEFORE spawn and handed to the supervisor via env:
  # it records itself there before spawning the executor, so even a pump
  # kill in the spawn window leaves sweep-visible evidence (no sidecar yet
  # also means no executor exists yet — safe to requeue).
  pidfile="$(exec_pidfile "$repo" "$ticket")"
  # Close the pump singleton lock FD in the child: an executor must not
  # inherit it (a dead pump would otherwise leave the lock held by the
  # executor's whole process tree, wedging every future pump). Executor
  # liveness is tracked by the sidecar + jobs ledger, not this lock.
  # The direct child is queue-supervisor.sh, which spawns the executor and
  # writes the sidecar outcome itself (see sidecar comment above).
  # setsid: the supervisor leads its own process group so a record-refusal
  # kill reaches the whole tree (supervisor + wrapper + opencode).
  # Pass --owner-confirmation through to the executor when the args file
  # carries it (ARGS already holds it; append only if somehow absent).
  local -a exec_args=("${ARGS[@]}")
  if [ -n "$owner_confirmation" ]; then
    local _oc_seen=0 _oc_i
    for ((_oc_i = 0; _oc_i < ${#exec_args[@]}; _oc_i++)); do
      if [ "${exec_args[$_oc_i]}" = "--owner-confirmation" ]; then _oc_seen=1; break; fi
    done
    [ "$_oc_seen" = "1" ] || exec_args+=(--owner-confirmation "$owner_confirmation")
  fi
  if command -v setsid >/dev/null 2>&1; then
    QP_EXEC_BIN="$EXEC_BIN" QP_PIDFILE="$pidfile" QP_JOB_ID="$JOB_ID" QP_BRIEF_FILE="$brief" \
      setsid bash "$SUP_BIN" "${exec_args[@]}" {PUMP_LOCK_FD}>&- &
  else
    QP_EXEC_BIN="$EXEC_BIN" QP_PIDFILE="$pidfile" QP_JOB_ID="$JOB_ID" QP_BRIEF_FILE="$brief" \
      bash "$SUP_BIN" "${exec_args[@]}" {PUMP_LOCK_FD}>&- &
  fi
  exec_pid=$!
  start_ts=""
  _psline="$(proc_state_start "$exec_pid" 2>/dev/null || true)"
  [ -n "$_psline" ] && start_ts="${_psline##* }"
  # No pump sidecar write here: the supervisor records itself pre-spawn and
  # is the sole writer, so initial/marker writes can never clobber each
  # other. start_ts is only the fallback marker identity (below).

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
  bash "$MODE_BIN" stop-local >/dev/null 2>&1 || true

  if [ "$exec_code" -ne 0 ]; then
    # Sidecar kept with the recorded failure: crash evidence for stale-sweep.
    bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: exec exited $exec_code" >/dev/null
    echo "queue-pump: exec failed for $ticket (exit $exec_code); blocked, continuing" >&2
    return 2
  fi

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

  bash "$QUEUE_BIN" finish --repo "$repo" --ticket "$ticket" >/dev/null
  rm -f "$pidfile"
  echo "queue-pump: done repo=$repo ticket=$ticket"
  return 0
}

main() {
  if ! mem_ok; then
    echo "queue-pump: parking the queue" >&2
    exit 0
  fi
  bash "$QUEUE_BIN" stale-sweep >/dev/null
  local done_count=0 next repo ticket rc
  while true; do
    if [ "$MAX" != "0" ] && [ "$done_count" -ge "$MAX" ]; then
      break
    fi
    if ! mem_ok; then
      echo "queue-pump: stopping mid-drain" >&2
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
