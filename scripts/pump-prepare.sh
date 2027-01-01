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
#     MAIN_DIR_BIN, PUMP_LOCK_FD (closed in spawn children),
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
#     "$SUP_BIN"/"$EXEC_BIN" invocations, git (tip/dir
#     resolution), head, setsid (supervisor spawn when present), date,
#     grep, cat, mktemp, rm, printf; sibling fns brief_of / read_args /
#     arg_value / exec_pidfile / parked_file (pump-queue.sh), queue_slug +
#     proc_state_start (queue-lib.sh). Body never calls
#     write_sidecar_marker (the supervisor owns the sidecar).

consec_failures() { # <outcomes-file> <repo> <ticket> <marker-ts>: trailing consecutive rc!=0 rows for (repo,ticket), any lane; rows with ts_epoch <= marker-ts ignored; success (rc=0) resets; missing file -> 0
  local _f="$1" _repo="$2" _ticket="$3" _mts="${4:-0}"
  [ -f "$_f" ] || { printf '0\n'; return 0; }
  awk -F'\t' -v repo="$_repo" -v ticket="$_ticket" -v mts="$_mts" '
    NR==1 && $1=="ts_epoch" { next }
    $3 != ticket || $5 != repo { next }
    ($1+0) <= mts { next }
    $6 == "0" { c=0; next }
    { c++ }
    END { print c+0 }' "$_f" 2>/dev/null || printf '0\n'
}

unblock_marker_ts() { # <repo> <ticket>: ts_epoch from the manual-retry .unblocked marker (repo-queue.sh); 0 if absent/invalid
  local _mf _ts=""
  _mf="$STATE/queue/$(queue_slug "$1")__$2.unblocked"
  [ -f "$_mf" ] && _ts="$(awk -F= '$1=="ts_epoch"{print $2; exit}' "$_mf" 2>/dev/null || true)"
  case "$_ts" in ''|*[!0-9]*) _ts=0 ;; esac
  printf '%s\n' "$_ts"
}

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
  # v1s7 fix MUST3: clear the provider-fallback tried-once guard at the
  # start of each queue run so requeue/reused ticket names can fallback again.
  rm -f "$STATE/runs/$(queue_slug "$repo")__$ticket/provider-fallback.txt" 2>/dev/null || true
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

  # Consecutive-failure stop (E3, v1 step 4; replaces stuck-detect.sh):
  # >=3 trailing rc!=0 dispatch-outcomes rows for this (repo,ticket) --
  # any lane -- block instead of re-dispatching. A success row resets
  # the count; rows at/before the manual-unblock marker do not count.
  local consec=0
  consec="$(consec_failures "$STATE/dispatch-outcomes.tsv" "$repo" "$ticket" "$(unblock_marker_ts "$repo" "$ticket")")"
  if [ "$consec" -ge 3 ]; then
    bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: stuck loop detected for $ticket repo=$repo ticket=$ticket lane=$lane consecutive_failures=$consec" >/dev/null
    echo "queue-pump: stuck loop detected for $ticket consecutive_failures=$consec repo=$repo; blocked, continuing" >&2
    return 2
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
