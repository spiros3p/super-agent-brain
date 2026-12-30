#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck disable=SC2034 # PREP_*/QP_PARKED_SKIP written here, read by entry main + pump-finalize (seam-splits S5)
# pump-prepare.sh - per-ticket prepare step extracted from queue-pump.sh
# (seam-splits S5). Function body verbatim from entry.
# Sourced only by queue-pump.sh: function definitions, no exec side effects.
# Never call run_one_prepare in a subshell (PREP_* writes would be lost).
#
# PREP_* contract: # Batch state (main-owned; run_one_prepare fills PREP_*, main snapshots
# them into B_* arrays per spawned ticket, run_one_finalize restores).
#
# Globals contract:
#   Read: STATE, ROOT, QUEUE_BIN, GUARD_BIN, EXEC_BIN, SUP_BIN, JOBS_BIN,
#     STUCK_BIN, MAIN_DIR_BIN, PUMP_LOCK_FD (closed in spawn children),
#     TMPDIR (env, tmp paths), QP_PARKED_SKIP (park writes),
#     QP_JOB_COUNTER (incremented here), ARGS (via read_args).
#   Written: PREP_REPO, PREP_TICKET, PREP_LANE, PREP_HAVE_DIR,
#     PREP_TIP_BEFORE, PREP_PIDFILE, PREP_JOB_ID, PREP_EXEC_PID,
#     PREP_START_TS, QP_JOB_COUNTER, QP_PARKED_SKIP (park path), ARGS
#     (via read_args, pump-queue.sh).
#   FDs touched: PUMP_LOCK_FD inherited at call time and closed in the
#     spawned supervisor/wrapper children ({PUMP_LOCK_FD}>&- redirections;
#     the pump keeps its own copy and holds the singleton lock).
#   External commands: bash "$QUEUE_BIN"/"$GUARD_BIN"/"$JOBS_BIN"/
#     "$STUCK_BIN"/"$SUP_BIN"/"$EXEC_BIN" invocations, git (tip/dir
#     resolution), head, setsid (supervisor spawn when present), date,
#     grep, cat, mktemp, rm, printf; sibling fns brief_of / read_args /
#     arg_value / exec_pidfile / parked_file (pump-queue.sh), queue_slug +
#     proc_state_start (queue-lib.sh). Body never calls
#     write_sidecar_marker (the supervisor owns the sidecar).

run_one_prepare() { # <repo> <ticket> -> 0 spawned (PREP_* set), 2 continue loop (consumed without spawn)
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

  # ensure-local runs ONCE in main before the drain loop (R2); never here.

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
  local exec_pid start_ts pidfile JOB_ID
  QP_JOB_COUNTER=$((QP_JOB_COUNTER + 1))
  JOB_ID="queue-pump-$$-$(date +%s)-$QP_JOB_COUNTER-$(queue_slug "$repo")"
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
  # setsid: the supervisor leads its own process group (whole tree signalable).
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

  # Record-only ledger (R2): a record failure warns and the spawn continues
  # (never kill/requeue for a ledger write failure).
  if ! bash "$JOBS_BIN" record --job-id "$JOB_ID" --ticket "$ticket" --lane "${lane:-build}" --pid "$exec_pid" >/dev/null; then
    echo "queue-pump: WARN: jobs record failed for $ticket (job_id=$JOB_ID); continuing spawn (record-only ledger)" >&2
  fi

  # Spawned + recorded: hand the identity to the batch waiter/finalizer.
  # The supervisor runs detached (setsid, own pidfile namespace), so the
  # caller may spawn further batch members before waiting on this one.
  PREP_REPO="$repo"; PREP_TICKET="$ticket"; PREP_LANE="${lane:-}"
  PREP_HAVE_DIR="$have_dir"; PREP_TIP_BEFORE="$tip_before"
  PREP_PIDFILE="$pidfile"; PREP_JOB_ID="$JOB_ID"; PREP_EXEC_PID="$exec_pid"
  PREP_START_TS="$start_ts"
  return 0
}
