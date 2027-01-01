#!/usr/bin/env bash
# Offline tests for scripts/queue-pump.sh. Builds a temp root with a
# workspace.conf, two service main dirs, lane files, a logging jobs-ledger
# wrapper, and stub executor-mode/opencode-exec binaries. No network, no
# real executor.
# Covers: drain order (review before build), --pid passing to the jobs
# ledger, guard failure -> blocked, cross-repo same-ticket drain.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

TMP="$(mktemp -d /tmp/queue-pump-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

mkdir -p "$TMP/scripts" "$TMP/opencode/models" "$TMP/svc-a" "$TMP/svc-b"
cp "$HERE/main-dir.sh" "$TMP/scripts/main-dir.sh"
cp "$HERE/repo-queue.sh" "$TMP/scripts/repo-queue.sh"
cp "$HERE/queue-pump.sh" "$TMP/scripts/queue-pump.sh"
cp "$HERE/queue-lib.sh" "$TMP/scripts/queue-lib.sh"
cp "$HERE/pump-queue.sh" "$TMP/scripts/pump-queue.sh"
cp "$HERE/pump-prepare.sh" "$TMP/scripts/pump-prepare.sh"
cp "$HERE/pump-finalize.sh" "$TMP/scripts/pump-finalize.sh"
cp "$HERE/queue-supervisor.sh" "$TMP/scripts/queue-supervisor.sh"
cp "$HERE/dispatch-guard.sh" "$TMP/scripts/dispatch-guard.sh"
cp "$HERE/ledger-lib.sh" "$TMP/scripts/ledger-lib.sh"
cp "$HERE/conf-lib.sh" "$TMP/scripts/conf-lib.sh"
cp "$HERE/dispatch-rules.sh" "$TMP/scripts/dispatch-rules.sh"
cp "$HERE/scripted-commit.sh" "$TMP/scripts/scripted-commit.sh"
cp "$HERE/check-brief-secrets.sh" "$TMP/scripts/check-brief-secrets.sh"
cp "$HERE/../routing.json" "$TMP/routing.json"
cp "$HERE/orchestrator-jobs.sh" "$TMP/scripts/orchestrator-jobs.real.sh"
printf 'svc-a|git@example.com:org/svc-a.git\nsvc-b|git@example.com:org/svc-b.git\n' >"$TMP/scripts/workspace.conf"
cat >"$TMP/opencode/models/build.json" <<'EOF'
{"agent": "build", "model": "opencode-go/muse-spark-1.3-contributor"}
EOF
cat >"$TMP/opencode/models/review.json" <<'EOF'
{"agent": "plan", "model": "opencode-go/claude-haiku-5-5", "variant": "high"}
EOF
for d in svc-a svc-b; do
  git init -q "$TMP/$d" 2>/dev/null
  git -C "$TMP/$d" config user.email "test@example.com"
  git -C "$TMP/$d" config user.name "test"
  git -C "$TMP/$d" config commit.gpgsign false
  printf 'x\n' >"$TMP/$d/file.txt"
  git -C "$TMP/$d" add -A
  git -C "$TMP/$d" commit -qm "init $d"
done

# Stub executor-mode: always healthy (no real slot probing here).
cat >"$TMP/scripts/executor-mode.sh" <<'EOF'
#!/usr/bin/env bash
if [ -n "${PUMP_MODE_COUNT_FILE:-}" ]; then printf '%s\n' "${1:-}" >>"$PUMP_MODE_COUNT_FILE"; fi
if [ -n "${PUMP_MODE_FAIL_FILE:-}" ] && [ -f "$PUMP_MODE_FAIL_FILE" ] && [ "${1:-}" = "ensure-local" ]; then
  echo "executor-mode stub: ensure-local refused" >&2; exit 1
fi
case "${1:-}" in
  ensure-local|stop-local) exit 0 ;;
  *) echo "executor-mode stub: unknown command ${1:-}" >&2; exit 1 ;;
esac
EOF
# Stub opencode-exec: log argv, succeed (no real executor runs).
# Per-arg log catches word-splitting regressions (paths with spaces).
# Mimics the real wrapper's safe-attach (opencode/<ticket> cut from the
# local base branch, never carried over from a previous ticket branch),
# then per PUMP_STUB_MODE: noop (nothing), dirty (edit, no commit),
# emptycommit (--allow-empty commit), or commit (edit + commit; default
# for build lanes, noop for review lanes).
cat >"$TMP/scripts/opencode-exec.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${PUMP_EXEC_LOG:?missing PUMP_EXEC_LOG}"
printf '<%s>\n' "$@" >>"${PUMP_EXEC_ARGS_LOG:-/dev/null}"
if [ -n "${PUMP_EXEC_PIDFILE:-}" ]; then printf '%s' "$$" >"$PUMP_EXEC_PIDFILE"; fi
stub_dir=""; stub_ticket=""; stub_lane=""; stub_tclass=""; stub_brief=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dir) stub_dir="${2:-}"; shift 2 ;;
    --ticket) stub_ticket="${2:-}"; shift 2 ;;
    --lane) stub_lane="${2:-}"; shift 2 ;;
    --task-class) stub_tclass="${2:-}"; shift 2 ;;
    --) shift; stub_brief="$*"; break ;;
    *) shift ;;
  esac
done
# Optional overlap marks (audit-p0 B3 concurrency tests): nanosecond
# start/end stamps per ticket under PUMP_EXEC_MARK_DIR, bracketing sleep.
if [ -n "${PUMP_EXEC_MARK_DIR:-}" ] && [ -n "$stub_ticket" ]; then
  date +%s%N >"$PUMP_EXEC_MARK_DIR/$stub_ticket.start"
fi
if [ -n "${PUMP_EXEC_SLEEP_TICKET:-}" ] && [ "$stub_ticket" = "$PUMP_EXEC_SLEEP_TICKET" ]; then
  sleep "${PUMP_EXEC_SLEEP_TICKET_SECS:-3}"
elif [ -n "${PUMP_EXEC_SLEEP:-}" ]; then sleep "$PUMP_EXEC_SLEEP"; fi
if [ -n "${PUMP_EXEC_MARK_DIR:-}" ] && [ -n "$stub_ticket" ]; then
  date +%s%N >"$PUMP_EXEC_MARK_DIR/$stub_ticket.end"
fi
# Optional: mimic the real wrapper landing dispatch evidence under
# OPENCODE_EXEC_STATE (proves the pump exported its resolved STATE there).
if [ -n "${PUMP_STUB_LOG_DISPATCH:-}" ] && [ -n "${stub_ticket:-}" ]; then
  printf '%s\t2026-11-20T00:00:00Z\t%s\tbuild\tm\t-\t%s\tbuild\t-\n' "$(date +%s)" "${stub_lane:-build}" "$stub_ticket" >>"${OPENCODE_EXEC_STATE:?}/dispatch-log.tsv"
fi
if [ -n "${PUMP_STUB_FAIL_TICKET:-}" ] && [ -n "$stub_ticket" ] && [ "$stub_ticket" = "$PUMP_STUB_FAIL_TICKET" ]; then
  exit 3
fi
stub_mode="${PUMP_STUB_MODE:-}"
if [ -z "$stub_mode" ]; then
  case "$stub_lane" in review*) stub_mode=noop ;; *) stub_mode=commit ;; esac
fi
if [ -n "$stub_dir" ] && [ -n "$stub_ticket" ] && git -C "$stub_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  if git -C "$stub_dir" rev-parse --verify --quiet "refs/heads/opencode/$stub_ticket" >/dev/null 2>&1; then
    git -C "$stub_dir" checkout -q "opencode/$stub_ticket"
  else
    stub_base=""
    for _b in dev main master; do
      if git -C "$stub_dir" rev-parse --verify --quiet "refs/heads/$_b" >/dev/null 2>&1; then stub_base="refs/heads/$_b"; break; fi
    done
    if [ -n "$stub_base" ]; then
      git -C "$stub_dir" checkout -q -b "opencode/$stub_ticket" "$stub_base"
    else
      git -C "$stub_dir" checkout -q -b "opencode/$stub_ticket"
    fi
  fi
  # v1 step 7 stub behaviors (mounted after branch attach):
  # provider-fail lanes (nonzero + provider text in spawn-output capture,
  # optional dirty partial file), verify-fail business exit 24,
  # stateful reviewers writing review-output.txt + review-outcomes.tsv.
  _slug="$(basename "$stub_dir")"
  if [ -n "${DISPATCH_GUARD_ROOT:-}" ] && [ "$stub_dir" = "$DISPATCH_GUARD_ROOT" ]; then _slug="platform"; fi
  _rd="${OPENCODE_EXEC_STATE:-}/runs/${_slug}__${stub_ticket}"
  if [ -n "${PUMP_STUB_STDOUT_PHRASE_TICKET:-}" ] && [ "$stub_ticket" = "$PUMP_STUB_STDOUT_PHRASE_TICKET" ]; then
    mkdir -p "$_rd" 2>/dev/null || true
    printf 'model prose discussing a connection reset scenario\n' >"$_rd/spawn-output.txt"
    printf 'plain agent error\n' >"$_rd/spawn-output.err"
    echo "agent failed" >&2
    exit 3
  fi
  case " ${PUMP_STUB_PROVIDER_FAIL_LANES:-} " in
    *" $stub_lane "*)
      mkdir -p "$_rd" 2>/dev/null || true
      printf 'Error: provider error: upstream rate limit exceeded (HTTP 429); connection reset by peer\n' >>"$_rd/spawn-output.err"
      printf 'provider error: rate limit exceeded\n' >&2
      if [ -n "${PUMP_STUB_PROVIDER_DIRTY:-}" ]; then printf 'partial work\n' >"$stub_dir/partial.txt"; fi
      if [ -n "${PUMP_STUB_PROVIDER_FTX:-}" ]; then printf 'precious-uncommitted\n' >"$stub_dir/f.txt"; fi
      if [ -n "${PUMP_STUB_TOUCH_FLAG:-}" ]; then : >"$PUMP_STUB_TOUCH_FLAG"; fi
      if [ -n "${PUMP_STUB_PROVIDER_SECRET:-}" ]; then printf 'TOKEN=notreal\n' >"$stub_dir/.env"; fi
      if [ -n "${PUMP_STUB_PROVIDER_JUNK:-}" ]; then mkdir -p "$stub_dir/node_modules/pkg"; printf 'junk\n' >"$stub_dir/node_modules/pkg/index.js"; fi
      exit 7 ;;
  esac
  if [ -n "${PUMP_STUB_VERIFY_FAIL_TICKET:-}" ] && [ "$stub_ticket" = "$PUMP_STUB_VERIFY_FAIL_TICKET" ]; then
    mkdir -p "$_rd" 2>/dev/null || true
    printf 'verify=fail verify_turns=2\n' >"$_rd/last-run.txt"
    exit 24
  fi
  case "$stub_lane" in
    review|review-fallback)
      if [ -n "${PUMP_STUB_REVIEW_DIR:-}" ] && [ -n "${PUMP_REVIEW_MODE:-}" ]; then
        mkdir -p "$PUMP_STUB_REVIEW_DIR" "$_rd" 2>/dev/null || true
        _cntf="$PUMP_STUB_REVIEW_DIR/$stub_ticket.count"; _n=0
        [ -f "$_cntf" ] && _n="$(cat "$_cntf" 2>/dev/null || echo 0)"
        case "$_n" in ''|*[!0-9]*) _n=0 ;; esac; _n=$((_n + 1)); printf '%s\n' "$_n" >"$_cntf"
        _head="$(git -C "$stub_dir" rev-parse HEAD 2>/dev/null || true)"
        _outcome="ok"; _ev="marker"; _status="approved"
        case "$PUMP_REVIEW_MODE" in
          reject-first) if [ "$_n" = "1" ]; then _outcome="rejected"; _status="rejected"; fi ;;
          reject-seeded) if [ "$_n" = "1" ]; then _outcome="__norow__"; _status="rejected"; else _outcome="ok"; _status="approved"; fi ;;
          always-reject) _outcome="rejected"; _status="rejected" ;;
          unverified|unverified-provider) _outcome="unverified"; _ev="malformed"; _status="bogus" ;;
        esac
        {
          printf '## Must fix\n- must-fix-alpha broken thing\n## Should fix\n- should-fix-beta polish\n'
          if [ "$PUMP_REVIEW_MODE" = "unverified-provider" ]; then printf 'connection reset by peer while reviewing\n'; fi
          printf 'SABO_FILES 1\nSABO_FILE file.txt\n'
          if [ "$_status" = "bogus" ]; then printf 'SABO_RESULT bogus\n'; else printf 'SABO_RESULT status=%s head=%s\n' "$_status" "$_head"; fi
        } >"$_rd/review-output.txt"
        if [ "$_outcome" != "__norow__" ]; then
          _outf="${OPENCODE_EXEC_STATE:-}/review-outcomes.tsv"
          [ -f "$_outf" ] || printf 'ts_epoch\tts_iso\tticket\thead_sha\toutcome\tmodel\tlane\tevidence_class\n' >"$_outf"
          printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date +%s)" "$(date -u +%FT%TZ)" "$stub_ticket" "$_head" "$_outcome" "stub-model" "$stub_lane" "$_ev" >>"$_outf"
        fi
        if [ "$_outcome" = "unverified" ]; then exit 1; fi # real wrapper: unverified -> rc1 (v1s7 MUST2)
        exit 0
      fi ;;
  esac
  if [ "$stub_tclass" = "fix" ]; then
    printf 'repair\n' >"$stub_dir/repair-marker.txt"
    if [ -n "${PUMP_STUB_REPAIR_BRIEF_FILE:-}" ]; then printf '%s' "$stub_brief" >"$PUMP_STUB_REPAIR_BRIEF_FILE"; fi
  fi
  case "$stub_mode" in
    commit)
      printf 'work %s\n' "$stub_ticket" >>"$stub_dir/file.txt"
      git -C "$stub_dir" add -A
      git -C "$stub_dir" commit -qm "stub $stub_ticket"
      ;;
    commitdirty)
      printf 'work %s\n' "$stub_ticket" >>"$stub_dir/file.txt"
      git -C "$stub_dir" add -A
      git -C "$stub_dir" commit -qm "stub $stub_ticket"
      printf 'leftover %s\n' "$stub_ticket" >>"$stub_dir/file.txt"
      ;;
    dirty) printf 'work %s\n' "$stub_ticket" >>"$stub_dir/file.txt" ;;
    emptycommit) git -C "$stub_dir" commit --allow-empty -qm "stub empty $stub_ticket" ;;
    noop) ;;
  esac
fi
# Optional: signal the fake-git shim (E1 critic test) to start failing
# `git status` from here on — i.e. only for the pump's post-run critic.
if [ -n "${PUMP_STUB_TOUCH_FLAG:-}" ]; then : >"$PUMP_STUB_TOUCH_FLAG"; fi
exit 0
EOF
# Logging jobs-ledger wrapper: record argv, delegate to the real ledger.
# Refuses record when $PUMP_REFUSE_FILE exists (record-refusal test).
cat >"$TMP/scripts/orchestrator-jobs.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${PUMP_JOBS_LOG:?missing PUMP_JOBS_LOG}"
if [ -n "${PUMP_REFUSE_FILE:-}" ] && [ -f "$PUMP_REFUSE_FILE" ] && [ "${1:-}" = "record" ]; then
  echo "orchestrator-jobs stub: refused (second local)" >&2; exit 64
fi
exec bash "$(dirname "${BASH_SOURCE[0]}")/orchestrator-jobs.real.sh" "$@"
EOF
# Stub quota-meter (S3 quota refresh): writes a fresh low-percent
# snapshot to --snapshot FILE; fails (writes nothing) when
# $QUOTA_METER_FAIL_FILE exists.
cat >"$TMP/scripts/quota-meter.sh" <<'EOF'
#!/usr/bin/env bash
snap=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --snapshot) snap="${2:-}"; shift 2 ;;
    *) shift ;;
  esac
done
# F06 lock-ordering proof hooks (v1 step 5): marker at refresh start,
# then block inside the (slow network) refresh until the test creates
# the wait-file (bounded ~20s so a broken test cannot hang forever).
if [ -n "${QUOTA_METER_MARKER:-}" ]; then : >"$QUOTA_METER_MARKER"; fi
if [ -n "${QUOTA_METER_WAIT_FILE:-}" ]; then
  _qw=0
  while [ ! -f "$QUOTA_METER_WAIT_FILE" ] && [ "$_qw" -lt 200 ]; do sleep 0.1; _qw=$((_qw+1)); done
fi
if [ -n "${QUOTA_METER_FAIL_FILE:-}" ] && [ -f "$QUOTA_METER_FAIL_FILE" ]; then
  echo "quota-meter stub: transport fail" >&2; exit 4
fi
[ -n "$snap" ] || { echo "quota-meter stub: no --snapshot path" >&2; exit 4; }
mkdir -p "$(dirname "$snap")" || exit 4
{
  printf '# quota-snapshot\t1\n'
  printf 'ts_epoch\tts_iso\twindow\tpercent\tresets_at\tstatus\n'
  printf '%s\t2026-12-27T00:00:00Z\trolling\t10\t-\tok\n' "$(date +%s)"
} >"$snap" || exit 4
exit "${QUOTA_METER_EXIT:-0}"
EOF
chmod +x "$TMP/scripts/"*.sh

Q="$TMP/scripts/repo-queue.sh"
PUMP="$TMP/scripts/queue-pump.sh"
export REPO_QUEUE_STATE="$TMP/state"
export DISPATCH_GUARD_ROOT="$TMP"
export PUMP_EXEC_LOG="$TMP/exec.log"
export PUMP_JOBS_LOG="$TMP/jobs.log"
export PUMP_EXEC_ARGS_LOG="$TMP/exec-args.log"
: >"$PUMP_EXEC_LOG"; : >"$PUMP_JOBS_LOG"; : >"$PUMP_EXEC_ARGS_LOG"

PASS=0; FAIL_COUNT=0
expect_pass() { # <name> <args...>
  local name="$1"; shift
  if "$@" >/dev/null 2>"$TMP/$name.err"; then
    echo "ok: $name (pass as expected)"; PASS=$((PASS+1))
  else
    echo "NOT OK: $name should PASS but failed:"; cat "$TMP/$name.err"; FAIL_COUNT=$((FAIL_COUNT+1))
  fi
}

row_status() { # <repo> <ticket> -> status or empty
  awk -F'\t' -v r="$1" -v t="$2" 'NR > 1 && $1 == r && $2 == t { print $5 }' "$TMP/state/repo-queue.tsv"
}

# 1. drain order: build enqueued first, review second, review drains first.
bash "$Q" enqueue --repo svc-a --ticket b1 --lane build --task-class build --dir "$TMP/svc-a" --brief "build work" >/dev/null
sleep 1
bash "$Q" enqueue --repo svc-a --ticket r1 --lane review --task-class review --dir "$TMP/svc-a" --brief "review work" >/dev/null
expect_pass "pump-one" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a r1)" = "done" ] || { echo "NOT OK: review r1 should drain first (got [$(row_status svc-a r1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(row_status svc-a b1)" = "queued" ] || { echo "NOT OK: build b1 should still be queued (got [$(row_status svc-a b1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -q -- "--ticket r1" "$PUMP_EXEC_LOG" || { echo "NOT OK: exec stub never ran r1"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if grep -q -- "--ticket b1" "$PUMP_EXEC_LOG"; then echo "NOT OK: exec stub ran b1 too early"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
# 2. second pass drains the build.
expect_pass "pump-two" bash "$PUMP" --root "$TMP"
[ "$(row_status svc-a b1)" = "done" ] || { echo "NOT OK: build b1 should be done (got [$(row_status svc-a b1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
# 3. --pid reaches the jobs ledger on record (numeric, so prune_stale can
# reap killed pump runs instead of wedging the queue).
grep -q -- "--pid" "$PUMP_JOBS_LOG" || { echo "NOT OK: jobs record missing --pid"; cat "$PUMP_JOBS_LOG"; FAIL_COUNT=$((FAIL_COUNT+1)); }
pid_val="$(grep -o -- '--pid [0-9]*' "$PUMP_JOBS_LOG" | head -n 1 | awk '{ print $2 }')"
case "$pid_val" in ''|*[!0-9]*) echo "NOT OK: jobs --pid not numeric (got [$pid_val])"; FAIL_COUNT=$((FAIL_COUNT+1)) ;; *) echo "ok: jobs-pid-numeric ($pid_val)"; PASS=$((PASS+1)) ;; esac
# 4. guard failure -> blocked (dirty tree), exec not re-run.
bash "$Q" enqueue --repo svc-a --ticket g1 --lane build --task-class build --dir "$TMP/svc-a" --brief "guard me" >/dev/null
printf 'dirty\n' >>"$TMP/svc-a/file.txt"
exec_lines_before="$(wc -l <"$PUMP_EXEC_LOG")"
expect_pass "pump-guard-fail" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a g1)" = "blocked" ] || { echo "NOT OK: g1 should be blocked (got [$(row_status svc-a g1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(wc -l <"$PUMP_EXEC_LOG")" = "$exec_lines_before" ] || { echo "NOT OK: exec ran despite guard failure"; FAIL_COUNT=$((FAIL_COUNT+1)); }
git -C "$TMP/svc-a" checkout -q -- file.txt
bash "$Q" unblock --repo svc-a --ticket g1 >/dev/null
expect_pass "pump-guard-retry" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a g1)" = "done" ] || { echo "NOT OK: g1 should drain after clean+unblock (got [$(row_status svc-a g1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
# 5. cross-repo same ticket: both drain, payloads namespaced, exec sees
# each repo dir.
bash "$Q" enqueue --repo svc-a --ticket shared-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "brief A" >/dev/null
bash "$Q" enqueue --repo svc-b --ticket shared-1 --lane build --task-class build --dir "$TMP/svc-b" --brief "brief B" >/dev/null
[ -f "$TMP/state/queue/svc-a__shared-1.args" ] || { echo "NOT OK: missing svc-a payload"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ -f "$TMP/state/queue/svc-b__shared-1.args" ] || { echo "NOT OK: missing svc-b payload"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(cat "$TMP/state/queue/svc-a__shared-1.brief")" = "brief A" ] || { echo "NOT OK: svc-a brief clobbered"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(cat "$TMP/state/queue/svc-b__shared-1.brief")" = "brief B" ] || { echo "NOT OK: svc-b brief clobbered"; FAIL_COUNT=$((FAIL_COUNT+1)); }
expect_pass "pump-xrepo" bash "$PUMP" --root "$TMP"
[ "$(row_status svc-a shared-1)" = "done" ] || { echo "NOT OK: svc-a shared-1 not done (got [$(row_status svc-a shared-1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(row_status svc-b shared-1)" = "done" ] || { echo "NOT OK: svc-b shared-1 not done (got [$(row_status svc-b shared-1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -q -- "--dir $TMP/svc-a" "$PUMP_EXEC_LOG" || { echo "NOT OK: exec never ran svc-a dir"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -q -- "--dir $TMP/svc-b" "$PUMP_EXEC_LOG" || { echo "NOT OK: exec never ran svc-b dir"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__shared-1.brief" ] && [ ! -e "$TMP/state/queue/svc-b__shared-1.brief" ] || { echo "NOT OK: xrepo payloads not cleaned"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# 6. args file is one-per-line and paths with spaces reach the executor as
# ONE argv word (audit #11 item 2). Separate fixture root containing spaces.
SP="$TMP/space root"
mkdir -p "$SP/opencode" "$SP/svcspace"
cp -a "$TMP/scripts" "$SP/scripts"
cp "$TMP/routing.json" "$SP/routing.json"
cp -a "$TMP/opencode/models" "$SP/opencode/models"
printf 'svcspace|git@example.com:org/svc-space.git\n' >"$SP/scripts/workspace.conf"
git init -q "$SP/svcspace" 2>/dev/null
git -C "$SP/svcspace" config user.email "test@example.com"
git -C "$SP/svcspace" config user.name "test"
git -C "$SP/svcspace" config commit.gpgsign false
printf 'x\n' >"$SP/svcspace/file.txt"
git -C "$SP/svcspace" add -A
git -C "$SP/svcspace" commit -qm init
REPO_QUEUE_STATE="$SP/state" bash "$SP/scripts/repo-queue.sh" enqueue \
  --repo svcspace --ticket space-1 --lane build --task-class build \
  --dir "$SP/svcspace" --brief "spaced brief" >/dev/null
DISPATCH_GUARD_ROOT="$SP" REPO_QUEUE_STATE="$SP/state" \
  expect_pass "pump-spaces" bash "$SP/scripts/queue-pump.sh" --root "$SP"
grep -qxF -- "<$SP/svcspace>" "$PUMP_EXEC_ARGS_LOG" \
  || { echo "NOT OK: spaced dir split into multiple args"; grep -n "svc" "$PUMP_EXEC_ARGS_LOG" | tail -8; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(REPO_QUEUE_STATE="$SP/state" bash "$SP/scripts/repo-queue.sh" list | awk -F'\t' '$2=="space-1"{print $5}')" = "done" ] \
  || { echo "NOT OK: space-1 not done"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# 7. pump death with a LIVE executor child: stale-sweep must NOT requeue
# (audit #11 item 1: the double-run-in-one-checkout window).
bash "$Q" enqueue --repo svc-a --ticket pd1 --lane build --task-class build --dir "$TMP/svc-a" --brief "pump death" >/dev/null
PUMP_EXEC_SLEEP=30 bash "$PUMP" --root "$TMP" --max 1 >/dev/null 2>&1 &
pump_pid=$!
pidfile="$TMP/state/queue/svc-a__pd1.running"
child_pid=""
for _ in $(seq 1 100); do
  [ -f "$pidfile" ] && child_pid="$(cut -f1 "$pidfile" 2>/dev/null)" && [ -n "$child_pid" ] && break
  sleep 0.1
done
[ -n "$child_pid" ] || { echo "NOT OK: executor sidecar never appeared"; FAIL_COUNT=$((FAIL_COUNT+1)); }
kill -9 "$pump_pid" 2>/dev/null || true
wait "$pump_pid" 2>/dev/null || true
# The supervisor overwrites the sidecar with the executor pid right after
# spawn; re-read the settled pid before probing liveness.
sleep 0.5
new_child="$(cut -f1 "$pidfile" 2>/dev/null || true)"
[ -n "$new_child" ] && child_pid="$new_child"
kill -0 "$child_pid" 2>/dev/null || { echo "NOT OK: child died with pump (fixture broken)"; FAIL_COUNT=$((FAIL_COUNT+1)); }
sweep_out="$(bash "$Q" stale-sweep 2>&1)"
[ "$(row_status svc-a pd1)" = "running" ] \
  || { echo "NOT OK: pd1 requeued while child alive (got [$(row_status svc-a pd1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
case "$sweep_out" in
  *"executor pid=$child_pid alive"*) echo "ok: sweep-skips-live-child"; PASS=$((PASS+1)) ;;
  *) echo "NOT OK: sweep did not name live child: $sweep_out"; FAIL_COUNT=$((FAIL_COUNT+1)) ;;
esac
# 7b. pump singleton lock FD must NOT be inherited by the executor child:
# while the child still lives (pump dead), a fresh pump acquires the lock
# and drains-quiet instead of reporting "another pump holds the lock".
probe_out="$(bash "$PUMP" --root "$TMP" --max 1 2>&1)"
case "$probe_out" in
  *"queue drained"*) echo "ok: child-does-not-hold-pump-lock"; PASS=$((PASS+1)) ;;
  *) echo "NOT OK: child appears to hold pump lock: $probe_out"; FAIL_COUNT=$((FAIL_COUNT+1)) ;;
esac
exec_lines_before="$(wc -l <"$PUMP_EXEC_LOG")"
# Child is killed: the supervisor records failed,143 itself, so the sweep
# BLOCKS (like the live pump path) instead of re-running failed work.
kill "$child_pid" 2>/dev/null || true
sleep 0.5
bash "$Q" stale-sweep >/dev/null 2>&1
[ "$(row_status svc-a pd1)" = "blocked" ] \
  || { echo "NOT OK: pd1 should block after recorded child failure (got [$(row_status svc-a pd1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(wc -l <"$PUMP_EXEC_LOG")" = "$exec_lines_before" ] \
  || { echo "NOT OK: second exec ran concurrently"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ -f "$pidfile" ] || { echo "NOT OK: sidecar evidence removed on sweep-block"; FAIL_COUNT=$((FAIL_COUNT+1)); }
expect_pass "unblock-pd1" bash "$Q" unblock --repo svc-a --ticket pd1
expect_pass "pump-after-death" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a pd1)" = "done" ] || { echo "NOT OK: pd1 not done after redrive"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -f "$pidfile" ] || { echo "NOT OK: sidecar left behind after redrive finish"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# 8. PID-reuse guard: sidecar points at a LIVE process (this test shell) but
# with a bogus starttime. kill -0 would say alive; the starttime pin must
# prove it is not our executor, so the row requeues.
bash "$Q" enqueue --repo svc-a --ticket pr1 --lane build --task-class build --dir "$TMP/svc-a" --brief "pid reuse" >/dev/null
bash "$Q" start --repo svc-a --ticket pr1 --pid 999999 >/dev/null
printf '%s\t%s\t%s\n' "$$" "1" "queue-pump-dead-1" >"$TMP/state/queue/svc-a__pr1.running"
bash "$Q" stale-sweep >/dev/null 2>&1
[ "$(row_status svc-a pr1)" = "queued" ] \
  || { echo "NOT OK: pid-reuse row not requeued (got [$(row_status svc-a pr1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# 9. pump finished-but-killed-before-finish: done,0 marker makes the sweep
# BLOCK the row (post-run critics never ran; never finish swept work): reason
# recorded, brief/args kept, sidecar gone.
bash "$Q" enqueue --repo svc-a --ticket fin1 --lane build --task-class build --dir "$TMP/svc-a" --brief "finish sweep" >/dev/null
bash "$Q" start --repo svc-a --ticket fin1 --pid 999998 >/dev/null
printf '999998\t1\tqueue-pump-dead-2\tdone,0\n' >"$TMP/state/queue/svc-a__fin1.running"
bash "$Q" stale-sweep >/dev/null 2>&1
[ "$(row_status svc-a fin1)" = "blocked" ] \
  || { echo "NOT OK: fin1 not blocked by sweep (got [$(row_status svc-a fin1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "swept done,0; post-run critics not run; inspect then finish" "$TMP/state/queue/svc-a__fin1.blocked" 2>/dev/null \
  || { echo "NOT OK: fin1 block reason wrong ([$(cat "$TMP/state/queue/svc-a__fin1.blocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ -f "$TMP/state/queue/svc-a__fin1.brief" ] && [ -f "$TMP/state/queue/svc-a__fin1.args" ] \
  || { echo "NOT OK: fin1 payloads must survive sweep-block"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -f "$TMP/state/queue/svc-a__fin1.running" ] \
  || { echo "NOT OK: fin1 sidecar must be gone after sweep-block"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# 9b. done,0 sweep must clear the ticket's REAL job-ledger row (pins the
# 4-field sidecar parse: a 3-var read put "<job_id>\tdone,0" in cj and the
# clear silently failed). Live pid ($$) so ledger pruning cannot mask it.
bash "$Q" enqueue --repo svc-a --ticket fin2 --lane build --task-class build --dir "$TMP/svc-a" --brief "finish clears job" >/dev/null
bash "$Q" start --repo svc-a --ticket fin2 --pid 999996 >/dev/null
bash "$TMP/scripts/orchestrator-jobs.sh" record --job-id realjob1 --ticket fin2 --lane build --pid "$$" >/dev/null
printf '999996\t1\trealjob1\tdone,0\n' >"$TMP/state/queue/svc-a__fin2.running"
bash "$Q" stale-sweep >/dev/null 2>&1
[ "$(row_status svc-a fin2)" = "blocked" ] || { echo "NOT OK: fin2 not blocked by sweep (got [$(row_status svc-a fin2)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "swept done,0; post-run critics not run; inspect then finish" "$TMP/state/queue/svc-a__fin2.blocked" 2>/dev/null || { echo "NOT OK: fin2 block reason wrong"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ -f "$TMP/state/queue/svc-a__fin2.brief" ] && [ -f "$TMP/state/queue/svc-a__fin2.args" ] || { echo "NOT OK: fin2 payloads must survive sweep-block"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -f "$TMP/state/queue/svc-a__fin2.running" ] || { echo "NOT OK: fin2 sidecar must be gone after sweep-block"; FAIL_COUNT=$((FAIL_COUNT+1)); }
jobs_now="$(bash "$TMP/scripts/orchestrator-jobs.sh" list 2>/dev/null)"
case "$jobs_now" in
  *realjob1*) echo "NOT OK: realjob1 row survived done,0 sweep clear"; FAIL_COUNT=$((FAIL_COUNT+1)) ;;
  *) echo "ok: sweep-clears-real-job-row"; PASS=$((PASS+1)) ;;
esac

# Drain pr1 left queued by section 8 so later sections see an empty queue.
expect_pass "pump-drain-pr1" bash "$PUMP" --root "$TMP"
[ "$(row_status svc-a pr1)" = "done" ] || { echo "NOT OK: pr1 not drained (got [$(row_status svc-a pr1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# 10. jobs record failure continues (R2 record-only): the stub refuses
#     record -> pump WARNs, the spawn is NOT killed/requeued, ticket finishes.
bash "$Q" enqueue --repo svc-a --ticket rr1 --lane build --task-class build --dir "$TMP/svc-a" --brief "record fails" >/dev/null
export PUMP_REFUSE_FILE="$TMP/refuse-record"
: >"$PUMP_REFUSE_FILE"
refuse_rc=0
PUMP_EXEC_SLEEP=1 bash "$PUMP" --root "$TMP" --max 1 >/dev/null 2>"$TMP/pump-record-fail-continues.err" || refuse_rc=$?
[ "$refuse_rc" = "0" ] || { echo "NOT OK: pump-record-fail-continues want rc0 (got $refuse_rc)"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if [ "$refuse_rc" = "0" ]; then echo "ok: pump-record-fail-exit0"; PASS=$((PASS+1)); fi
[ "$(row_status svc-a rr1)" = "done" ] || { echo "NOT OK: rr1 should finish done despite record failure (got [$(row_status svc-a rr1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -q -- "--ticket rr1" "$PUMP_EXEC_LOG" || { echo "NOT OK: exec stub never ran rr1 (spawn killed?)"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if grep -qF "WARN: jobs record failed for rr1" "$TMP/pump-record-fail-continues.err"; then echo "ok: pump-record-fail-warns-continues"; PASS=$((PASS+1)); else echo "NOT OK: record-fail WARN line missing:"; cat "$TMP/pump-record-fail-continues.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
rm -f "$PUMP_REFUSE_FILE"
unset PUMP_REFUSE_FILE

# 10b. ensure-local failure (S3 infra exit): stub executor-mode refuses
# ensure-local -> pump requeues the ticket and exits 1; after the stub
# heals, the next pump drains it done.
bash "$Q" enqueue --repo svc-a --ticket ef1 --lane build --task-class build --dir "$TMP/svc-a" --brief "ensure-local fail" >/dev/null
export PUMP_MODE_FAIL_FILE="$TMP/mode-fail"
: >"$PUMP_MODE_FAIL_FILE"
ef_rc=0
bash "$PUMP" --root "$TMP" --max 1 >/dev/null 2>"$TMP/pump-ensure-local-fail.err" || ef_rc=$?
[ "$ef_rc" = "1" ] || { echo "NOT OK: pump-ensure-local-fail want pump rc1 (got $ef_rc)"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if [ "$ef_rc" = "1" ]; then echo "ok: pump-ensure-local-exit1"; PASS=$((PASS+1)); fi
[ "$(row_status svc-a ef1)" = "queued" ] || { echo "NOT OK: ef1 not requeued after ensure-local fail (got [$(row_status svc-a ef1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
rm -f "$PUMP_MODE_FAIL_FILE"
unset PUMP_MODE_FAIL_FILE
expect_pass "pump-post-ensure-local-drains" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a ef1)" = "done" ] || { echo "NOT OK: ef1 not done after ensure-local healed"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# 11. malformed args files block without exec: missing args, blank line.
bash "$Q" enqueue --repo svc-a --ticket bad1 --lane build --task-class build --dir "$TMP/svc-a" --brief "no args" >/dev/null
rm -f "$TMP/state/queue/svc-a__bad1.args"
exec_lines_before="$(wc -l <"$PUMP_EXEC_LOG")"
expect_pass "pump-missing-args" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a bad1)" = "blocked" ] || { echo "NOT OK: bad1 not blocked on missing args"; FAIL_COUNT=$((FAIL_COUNT+1)); }
bash "$Q" enqueue --repo svc-a --ticket bad2 --lane build --task-class build --dir "$TMP/svc-a" --brief "blank args" >/dev/null
printf -- '--lane\n\nbuild\n' >"$TMP/state/queue/svc-a__bad2.args"
expect_pass "pump-blank-args" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a bad2)" = "blocked" ] || { echo "NOT OK: bad2 not blocked on blank-line args"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(wc -l <"$PUMP_EXEC_LOG")" = "$exec_lines_before" ] || { echo "NOT OK: exec ran despite malformed args"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# 12. pump death while the executor runs to success: the supervisor records
# done,0 itself, stale-sweep BLOCKS the row (critics not run), work never
# re-runs (audit3 #2).
bash "$Q" enqueue --repo svc-a --ticket pd2 --lane build --task-class build --dir "$TMP/svc-a" --brief "pump death success" >/dev/null
PUMP_EXEC_SLEEP=2 bash "$PUMP" --root "$TMP" --max 1 >/dev/null 2>&1 &
pump_pid=$!
pidfile2="$TMP/state/queue/svc-a__pd2.running"
for _ in $(seq 1 100); do [ -f "$pidfile2" ] && break; sleep 0.1; done
[ -f "$pidfile2" ] || { echo "NOT OK: pd2 sidecar never appeared"; FAIL_COUNT=$((FAIL_COUNT+1)); }
kill -9 "$pump_pid" 2>/dev/null || true
wait "$pump_pid" 2>/dev/null || true
# Poll for the supervisor's done,0 marker instead of a fixed sleep.
for _ in $(seq 1 100); do
  [ "$(cut -f4 "$pidfile2" 2>/dev/null || true)" = "done,0" ] && break
  sleep 0.1
done
bash "$Q" stale-sweep >/dev/null 2>&1
[ "$(row_status svc-a pd2)" = "blocked" ] || { echo "NOT OK: pd2 should be blocked via supervisor marker (got [$(row_status svc-a pd2)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "swept done,0; post-run critics not run; inspect then finish" "$TMP/state/queue/svc-a__pd2.blocked" 2>/dev/null || { echo "NOT OK: pd2 block reason wrong"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ -f "$TMP/state/queue/svc-a__pd2.brief" ] && [ -f "$TMP/state/queue/svc-a__pd2.args" ] || { echo "NOT OK: pd2 payloads must survive sweep-block"; FAIL_COUNT=$((FAIL_COUNT+1)); }
runs_pd2="$(grep -c -- '--ticket pd2' "$PUMP_EXEC_LOG" || true)"
[ "$runs_pd2" = "1" ] || { echo "NOT OK: pd2 executor ran $runs_pd2 times (want 1)"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -f "$pidfile2" ] || { echo "NOT OK: pd2 sidecar left behind"; FAIL_COUNT=$((FAIL_COUNT+1)); }
case "$(row_status svc-a pd2)" in
  blocked) if [ "$runs_pd2" = "1" ]; then echo "ok: pump-death-success-blocks-once"; PASS=$((PASS+1)); fi ;;
esac

# 12b. Post-run critics (IDEA-042): editing lanes only. Empty patch and
# finished-without-commit-evidence block loud; a commit finishes; a plan
# lane (review) no-op still finishes with critics skipped.
bash "$Q" enqueue --repo svc-a --ticket c-empty --lane build --task-class build --dir "$TMP/svc-a" --brief "empty patch" >/dev/null
export PUMP_STUB_MODE=noop
expect_pass "pump-critic-empty" bash "$PUMP" --root "$TMP" --max 1
unset PUMP_STUB_MODE
[ "$(row_status svc-a c-empty)" = "blocked" ] || { echo "NOT OK: c-empty should be blocked by empty-patch critic (got [$(row_status svc-a c-empty)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "pump: critic empty patch for c-empty" "$TMP/state/queue/svc-a__c-empty.blocked" 2>/dev/null || { echo "NOT OK: c-empty block reason wrong ([$(cat "$TMP/state/queue/svc-a__c-empty.blocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -f "$TMP/state/queue/svc-a__c-empty.running" ] || { echo "NOT OK: c-empty sidecar must be gone after critic fail"; FAIL_COUNT=$((FAIL_COUNT+1)); }
bash "$Q" enqueue --repo svc-a --ticket c-dirty --lane build --task-class build --dir "$TMP/svc-a" --brief "no evidence" >/dev/null
export PUMP_STUB_MODE=dirty
expect_pass "pump-critic-no-evidence" bash "$PUMP" --root "$TMP" --max 1
unset PUMP_STUB_MODE
[ "$(row_status svc-a c-dirty)" = "blocked" ] || { echo "NOT OK: c-dirty should be blocked by no-evidence critic (got [$(row_status svc-a c-dirty)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "pump: critic finished without commit evidence for c-dirty" "$TMP/state/queue/svc-a__c-dirty.blocked" 2>/dev/null || { echo "NOT OK: c-dirty block reason wrong ([$(cat "$TMP/state/queue/svc-a__c-dirty.blocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -f "$TMP/state/queue/svc-a__c-dirty.running" ] || { echo "NOT OK: c-dirty sidecar must be gone after critic fail"; FAIL_COUNT=$((FAIL_COUNT+1)); }
git -C "$TMP/svc-a" checkout -q -- file.txt
bash "$Q" enqueue --repo svc-a --ticket c-commit --lane build --task-class build --dir "$TMP/svc-a" --brief "commits work" >/dev/null
expect_pass "pump-critic-commit" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a c-commit)" = "done" ] || { echo "NOT OK: c-commit should finish (got [$(row_status svc-a c-commit)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__c-commit.blocked" ] || { echo "NOT OK: c-commit blocked marker remains"; FAIL_COUNT=$((FAIL_COUNT+1)); }
# Finding 8: commit followed by a dirty leftover blocks (dirty-tree critic).
bash "$Q" enqueue --repo svc-a --ticket c-dirtyafter --lane build --task-class build --dir "$TMP/svc-a" --brief "commit then leftover" >/dev/null
export PUMP_STUB_MODE=commitdirty
expect_pass "pump-critic-dirty-after" bash "$PUMP" --root "$TMP" --max 1
unset PUMP_STUB_MODE
[ "$(row_status svc-a c-dirtyafter)" = "blocked" ] || { echo "NOT OK: c-dirtyafter should block on dirty tree (got [$(row_status svc-a c-dirtyafter)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "pump: critic dirty tree after run for c-dirtyafter" "$TMP/state/queue/svc-a__c-dirtyafter.blocked" 2>/dev/null || { echo "NOT OK: c-dirtyafter block reason wrong ([$(cat "$TMP/state/queue/svc-a__c-dirtyafter.blocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -f "$TMP/state/queue/svc-a__c-dirtyafter.running" ] || { echo "NOT OK: c-dirtyafter sidecar must be gone after critic fail"; FAIL_COUNT=$((FAIL_COUNT+1)); }
git -C "$TMP/svc-a" checkout -q -- file.txt
bash "$Q" enqueue --repo svc-a --ticket c-emptycommit --lane build --task-class build --dir "$TMP/svc-a" --brief "allow-empty commit" >/dev/null
export PUMP_STUB_MODE=emptycommit
expect_pass "pump-critic-net-empty" bash "$PUMP" --root "$TMP" --max 1
unset PUMP_STUB_MODE
[ "$(row_status svc-a c-emptycommit)" = "blocked" ] || { echo "NOT OK: c-emptycommit should be blocked by net-empty critic (got [$(row_status svc-a c-emptycommit)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "pump: critic empty patch for c-emptycommit" "$TMP/state/queue/svc-a__c-emptycommit.blocked" 2>/dev/null || { echo "NOT OK: c-emptycommit block reason wrong ([$(cat "$TMP/state/queue/svc-a__c-emptycommit.blocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -f "$TMP/state/queue/svc-a__c-emptycommit.running" ] || { echo "NOT OK: c-emptycommit sidecar must be gone after critic fail"; FAIL_COUNT=$((FAIL_COUNT+1)); }
bash "$Q" enqueue --repo svc-a --ticket c-plan --lane review --task-class review --dir "$TMP/svc-a" --brief "plan noop" >/dev/null
export PUMP_STUB_MODE=noop
expect_pass "pump-critic-plan-skips" bash "$PUMP" --root "$TMP" --max 1
unset PUMP_STUB_MODE
[ "$(row_status svc-a c-plan)" = "done" ] || { echo "NOT OK: c-plan (review noop) should finish, critics skipped (got [$(row_status svc-a c-plan)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__c-plan.blocked" ] || { echo "NOT OK: c-plan blocked file should not exist"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# 12e. Tip-moved critic: a reused opencode/<ticket> branch pre-seeded with an
# old commit must NOT pass a no-op run on whole-history evidence; a stub run
# making a NEW commit on that branch finishes.
_old_base=""
for _b in dev main master; do
  if git -C "$TMP/svc-a" rev-parse --verify --quiet "refs/heads/$_b" >/dev/null 2>&1; then _old_base="$_b"; break; fi
done
[ -n "$_old_base" ] || { echo "NOT OK: no base branch to pre-seed c-old"; FAIL_COUNT=$((FAIL_COUNT+1)); }
git -C "$TMP/svc-a" checkout -q "$_old_base" 2>/dev/null || true
git -C "$TMP/svc-a" branch -D opencode/c-old >/dev/null 2>&1 || true
git -C "$TMP/svc-a" checkout -qb opencode/c-old
printf 'old seeded work\n' >>"$TMP/svc-a/file.txt"
git -C "$TMP/svc-a" add -A
git -C "$TMP/svc-a" commit -qm "old seeded commit"
git -C "$TMP/svc-a" checkout -q "$_old_base"
bash "$Q" enqueue --repo svc-a --ticket c-old --lane build --task-class build --dir "$TMP/svc-a" --brief "reused branch noop" >/dev/null
export PUMP_STUB_MODE=noop
expect_pass "pump-critic-old-branch-noop" bash "$PUMP" --root "$TMP" --max 1
unset PUMP_STUB_MODE
[ "$(row_status svc-a c-old)" = "blocked" ] || { echo "NOT OK: c-old noop on reused branch should block (got [$(row_status svc-a c-old)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "pump: critic empty patch for c-old (no new commits)" "$TMP/state/queue/svc-a__c-old.blocked" 2>/dev/null || { echo "NOT OK: c-old block reason wrong ([$(cat "$TMP/state/queue/svc-a__c-old.blocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -f "$TMP/state/queue/svc-a__c-old.running" ] || { echo "NOT OK: c-old sidecar must be gone after critic fail"; FAIL_COUNT=$((FAIL_COUNT+1)); }
bash "$Q" unblock --repo svc-a --ticket c-old >/dev/null
expect_pass "pump-critic-old-branch-commit" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a c-old)" = "done" ] || { echo "NOT OK: c-old new commit on reused branch should finish (got [$(row_status svc-a c-old)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# 12e2. Tip-moved-but-tree-identical: --allow-empty commit on a reused
# branch must block, even though whole-history vs base shows seeded work.
git -C "$TMP/svc-a" checkout -q "$_old_base" 2>/dev/null || true
git -C "$TMP/svc-a" branch -D opencode/c-old-empty >/dev/null 2>&1 || true
git -C "$TMP/svc-a" checkout -qb opencode/c-old-empty
printf 'old seeded work for empty\n' >>"$TMP/svc-a/file.txt"
git -C "$TMP/svc-a" add -A
git -C "$TMP/svc-a" commit -qm "old seeded commit for empty"
git -C "$TMP/svc-a" checkout -q "$_old_base"
bash "$Q" enqueue --repo svc-a --ticket c-old-empty --lane build --task-class build --dir "$TMP/svc-a" --brief "reused branch empty commit" >/dev/null
export PUMP_STUB_MODE=emptycommit
expect_pass "pump-critic-old-branch-emptycommit" bash "$PUMP" --root "$TMP" --max 1
unset PUMP_STUB_MODE
[ "$(row_status svc-a c-old-empty)" = "blocked" ] || { echo "NOT OK: c-old-empty empty commit on reused branch should block (got [$(row_status svc-a c-old-empty)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "pump: critic empty patch for c-old-empty (empty commit)" "$TMP/state/queue/svc-a__c-old-empty.blocked" 2>/dev/null || { echo "NOT OK: c-old-empty block reason wrong ([$(cat "$TMP/state/queue/svc-a__c-old-empty.blocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -f "$TMP/state/queue/svc-a__c-old-empty.running" ] || { echo "NOT OK: c-old-empty sidecar must be gone after critic fail"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# 12i. E1 critic git-status-failed: a shimmed `git status` (exit 128, armed
# by the stub executor only after its commit lands) must BLOCK with the
# named git-status-failed reason, never finish as done/clean.
REAL_GIT_PUMP="$(command -v git)"
mkdir -p "$TMP/fakebin"
cat >"$TMP/fakebin/git" <<FAKEGIT
#!/usr/bin/env bash
case "\$*" in
  *"status --porcelain"*)
    if [ -n "\${FAKE_GIT_FAIL_FLAG:-}" ] && [ -f "\$FAKE_GIT_FAIL_FLAG" ]; then
      echo "fake-git: status broken" >&2; exit 128
    fi
    ;;
esac
exec "$REAL_GIT_PUMP" "\$@"
FAKEGIT
chmod +x "$TMP/fakebin/git"
bash "$Q" enqueue --repo svc-a --ticket c-gitfail --lane build --task-class build --dir "$TMP/svc-a" --brief "status fails at critic" >/dev/null
expect_pass "pump-critic-git-status-fail" env PATH="$TMP/fakebin:$PATH" \
  FAKE_GIT_FAIL_FLAG="$TMP/fail-status.flag" PUMP_STUB_TOUCH_FLAG="$TMP/fail-status.flag" \
  bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a c-gitfail)" = "blocked" ] || { echo "NOT OK: c-gitfail should block on git-status-failed critic (got [$(row_status svc-a c-gitfail)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "pump: critic git-status-failed for c-gitfail" "$TMP/state/queue/svc-a__c-gitfail.blocked" 2>/dev/null || { echo "NOT OK: c-gitfail block reason wrong ([$(cat "$TMP/state/queue/svc-a__c-gitfail.blocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -f "$TMP/state/queue/svc-a__c-gitfail.running" ] || { echo "NOT OK: c-gitfail sidecar must be gone after critic fail"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if [ "$(row_status svc-a c-gitfail)" = "blocked" ]; then echo "ok: pump-critic-git-status-failed-blocks-not-done"; PASS=$((PASS+1)); fi
rm -f "$TMP/fail-status.flag"
git -C "$TMP/svc-a" checkout -q "$_old_base" 2>/dev/null || true

# 12c. Consecutive-failure stop (E3): pre-seeded dispatch-outcomes with
# >=3 trailing rc!=0 rows for (repo,ticket) blocks it, exec never runs.
bash "$Q" enqueue --repo svc-a --ticket stuck1 --lane build --task-class build --dir "$TMP/svc-a" --brief "stuck loop" >/dev/null
{
  printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha\n'
  for i in 1 2 3; do printf '%s\t2026-11-20T00:00:0%sZ\tstuck1\tbuild\tsvc-a\t1\tdeadbeef\n' "176363000$i" "$i"; done
} >"$TMP/state/dispatch-outcomes.tsv"
exec_lines_before="$(wc -l <"$PUMP_EXEC_LOG")"
# Pump now exports OPENCODE_EXEC_STATE=$STATE itself (state from REPO_QUEUE_STATE); no per-invocation pin needed.
expect_pass "pump-stuck-loop" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a stuck1)" = "blocked" ] || { echo "NOT OK: stuck1 should be blocked by stuck detector (got [$(row_status svc-a stuck1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "pump: stuck loop detected for stuck1" "$TMP/state/queue/svc-a__stuck1.blocked" 2>/dev/null || { echo "NOT OK: stuck1 block reason wrong ([$(cat "$TMP/state/queue/svc-a__stuck1.blocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "repo=svc-a ticket=stuck1 lane=build consecutive_failures=3" "$TMP/state/queue/svc-a__stuck1.blocked" 2>/dev/null || { echo "NOT OK: stuck1 block reason missing repo/ticket/lane/count ([$(cat "$TMP/state/queue/svc-a__stuck1.blocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(wc -l <"$PUMP_EXEC_LOG")" = "$exec_lines_before" ] || { echo "NOT OK: exec ran despite stuck detection"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if grep -q -- "--ticket stuck1" "$PUMP_EXEC_LOG"; then echo "NOT OK: exec stub ran stuck1"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
rm -f "$TMP/state/dispatch-outcomes.tsv"

# 12d. Other ticket stuck (same lane): queued ticket Y still dispatches
# and finishes (detector is global; pump blocks only on its own pair).
bash "$Q" enqueue --repo svc-a --ticket notstuck1 --lane build --task-class build --dir "$TMP/svc-a" --brief "other stuck drains" >/dev/null
{
  printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha\n'
  for i in 1 2 3; do printf '%s\t2026-11-20T00:00:0%sZ\tother-stuck\tbuild\tsvc-a\t1\tdeadbeef\n' "176363001$i" "$i"; done
} >"$TMP/state/dispatch-outcomes.tsv"
expect_pass "pump-other-stuck-drains" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a notstuck1)" = "done" ] || { echo "NOT OK: notstuck1 should finish despite other stuck pair (got [$(row_status svc-a notstuck1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -q -- "--ticket notstuck1" "$PUMP_EXEC_LOG" || { echo "NOT OK: exec stub never ran notstuck1"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__notstuck1.blocked" ] || { echo "NOT OK: notstuck1 blocked file should not exist"; FAIL_COUNT=$((FAIL_COUNT+1)); }
rm -f "$TMP/state/dispatch-outcomes.tsv"

# 12f. Single state rule: --state dir without OPENCODE_EXEC_STATE in env.
# Stuck scan reads the seeded log under --state, and executor dispatch
# evidence (stub landing under OPENCODE_EXEC_STATE) lands in that same dir.
STATE2="$TMP/state2"
mkdir -p "$STATE2"
REPO_QUEUE_STATE="$STATE2" bash "$Q" enqueue --repo svc-a --ticket state-stuck --lane build --task-class build --dir "$TMP/svc-a" --brief "state stuck" >/dev/null
{
  printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha\n'
  for i in 1 2 3; do printf '%s\t2026-11-20T00:00:0%sZ\tstate-stuck\tbuild\tsvc-a\t1\tdeadbeef\n' "176363002$i" "$i"; done
} >"$STATE2/dispatch-outcomes.tsv"
expect_pass "pump-state-stuck" env -u OPENCODE_EXEC_STATE bash "$PUMP" --root "$TMP" --state "$STATE2" --max 1
grep -qF "pump: stuck loop detected for state-stuck" "$STATE2/queue/svc-a__state-stuck.blocked" 2>/dev/null || { echo "NOT OK: state-stuck not blocked from --state log ([$(cat "$STATE2/queue/svc-a__state-stuck.blocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
REPO_QUEUE_STATE="$STATE2" bash "$Q" enqueue --repo svc-a --ticket state-land1 --lane build --task-class build --dir "$TMP/svc-a" --brief "state land" >/dev/null
expect_pass "pump-state-land" env -u OPENCODE_EXEC_STATE PUMP_STUB_LOG_DISPATCH=1 bash "$PUMP" --root "$TMP" --state "$STATE2" --max 1
_state2_status="$(REPO_QUEUE_STATE="$STATE2" bash "$Q" list | awk -F'\t' '$2=="state-land1"{print $5}')"
[ "$_state2_status" = "done" ] || { echo "NOT OK: state-land1 not done (got [$_state2_status])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if grep -qF "state-land1" "$STATE2/dispatch-log.tsv" 2>/dev/null; then echo "ok: pump-state-exec-evidence-lands-in-state"; PASS=$((PASS+1)); else echo "NOT OK: executor dispatch evidence did not land under --state dir"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
if [ -f "$TMP/.opencode-exec/dispatch-log.tsv" ] && grep -qF "state-land1" "$TMP/.opencode-exec/dispatch-log.tsv"; then echo "NOT OK: executor evidence split to default state"; FAIL_COUNT=$((FAIL_COUNT+1)); else echo "ok: pump-state-no-split-to-default"; PASS=$((PASS+1)); fi

# 12g. Preset OPENCODE_EXEC_STATE honored when neither --state nor
# REPO_QUEUE_STATE is set: stuck scan reads $alt, executor dispatch
# evidence lands under $alt (not the default state dir).
ALT="$TMP/state-alt"
mkdir -p "$ALT"
REPO_QUEUE_STATE="$ALT" bash "$Q" enqueue --repo svc-a --ticket env-stuck --lane build --task-class build --dir "$TMP/svc-a" --brief "env stuck" >/dev/null
{
  printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha\n'
  for i in 1 2 3; do printf '%s\t2026-11-20T00:00:0%sZ\tenv-stuck\tbuild\tsvc-a\t1\tdeadbeef\n' "176363003$i" "$i"; done
} >"$ALT/dispatch-outcomes.tsv"
exec_lines_before="$(wc -l <"$PUMP_EXEC_LOG")"
expect_pass "pump-env-state-stuck" env -u REPO_QUEUE_STATE OPENCODE_EXEC_STATE="$ALT" bash "$PUMP" --root "$TMP" --max 1
grep -qF "pump: stuck loop detected for env-stuck" "$ALT/queue/svc-a__env-stuck.blocked" 2>/dev/null || { echo "NOT OK: env-stuck not blocked from preset OPENCODE_EXEC_STATE log ([$(cat "$ALT/queue/svc-a__env-stuck.blocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(wc -l <"$PUMP_EXEC_LOG")" = "$exec_lines_before" ] || { echo "NOT OK: exec ran despite stuck detection under preset state"; FAIL_COUNT=$((FAIL_COUNT+1)); }
REPO_QUEUE_STATE="$ALT" bash "$Q" enqueue --repo svc-a --ticket env-land1 --lane build --task-class build --dir "$TMP/svc-a" --brief "env land" >/dev/null
expect_pass "pump-env-state-land" env -u REPO_QUEUE_STATE OPENCODE_EXEC_STATE="$ALT" PUMP_STUB_LOG_DISPATCH=1 bash "$PUMP" --root "$TMP" --max 1
_alt_status="$(REPO_QUEUE_STATE="$ALT" bash "$Q" list | awk -F'\t' '$2=="env-land1"{print $5}')"
[ "$_alt_status" = "done" ] || { echo "NOT OK: env-land1 not done (got [$_alt_status])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if grep -qF "env-land1" "$ALT/dispatch-log.tsv" 2>/dev/null; then echo "ok: pump-preset-exec-evidence-lands-in-alt"; PASS=$((PASS+1)); else echo "NOT OK: executor dispatch evidence did not land under preset OPENCODE_EXEC_STATE dir"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
if [ -f "$TMP/.opencode-exec/dispatch-log.tsv" ] && grep -qF "env-land1" "$TMP/.opencode-exec/dispatch-log.tsv"; then echo "NOT OK: executor evidence split to default state (preset env ignored)"; FAIL_COUNT=$((FAIL_COUNT+1)); else echo "ok: pump-preset-no-split-to-default"; PASS=$((PASS+1)); fi

# 12i. E3 success reset: F,F,S,F,F trailing -> count 2, ticket runs.
bash "$Q" enqueue --repo svc-a --ticket reset1 --lane build --task-class build --dir "$TMP/svc-a" --brief "success resets" >/dev/null
{
  printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha\n'
  printf '1763630201\t2026-11-20T00:00:01Z\treset1\tbuild\tsvc-a\t1\tdeadbeef\n'
  printf '1763630202\t2026-11-20T00:00:02Z\treset1\tbuild\tsvc-a\t1\tdeadbeef\n'
  printf '1763630203\t2026-11-20T00:00:03Z\treset1\tbuild\tsvc-a\t0\tdeadbeef\n'
  printf '1763630204\t2026-11-20T00:00:04Z\treset1\treview\tsvc-a\t24\tdeadbeef\n'
  printf '1763630205\t2026-11-20T00:00:05Z\treset1\tbuild\tsvc-a\t1\tdeadbeef\n'
} >"$TMP/state/dispatch-outcomes.tsv"
expect_pass "pump-stuck-success-reset" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a reset1)" = "done" ] || { echo "NOT OK: reset1 should run after success reset (got [$(row_status svc-a reset1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
rm -f "$TMP/state/dispatch-outcomes.tsv"

# 12j. E3 unblock window: 3 fails block; unblock marker resets the
# counting window; the run's success row + 2 new fails do not re-block.
bash "$Q" enqueue --repo svc-a --ticket ub1 --lane build --task-class build --dir "$TMP/svc-a" --brief "unblock window" >/dev/null
{
  printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha\n'
  for i in 1 2 3; do printf '%s\t2026-11-20T00:00:1%sZ\tub1\tbuild\tsvc-a\t1\tdeadbeef\n' "176363030$i" "$i"; done
} >"$TMP/state/dispatch-outcomes.tsv"
expect_pass "pump-stuck-blocks-first" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a ub1)" = "blocked" ] || { echo "NOT OK: ub1 should block at 3 consecutive fails (got [$(row_status svc-a ub1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
bash "$Q" unblock --repo svc-a --ticket ub1 >/dev/null
grep -qF "^ts_epoch=" "$TMP/state/queue/svc-a__ub1.unblocked" 2>/dev/null || grep -qE "^ts_epoch=[0-9]+" "$TMP/state/queue/svc-a__ub1.unblocked" 2>/dev/null || { echo "NOT OK: ub1 .unblocked marker missing/bad ([$(cat "$TMP/state/queue/svc-a__ub1.unblocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
_mts="$(awk -F= '$1=="ts_epoch"{print $2; exit}' "$TMP/state/queue/svc-a__ub1.unblocked" 2>/dev/null || true)"
expect_pass "pump-unblocked-runs" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a ub1)" = "done" ] || { echo "NOT OK: ub1 should run after unblock (got [$(row_status svc-a ub1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
printf '%s\t2026-11-20T00:02:00Z\tub1\tbuild\tsvc-a\t0\tdeadbeef\n' "$((_mts + 1))" >>"$TMP/state/dispatch-outcomes.tsv"
printf '%s\t2026-11-20T00:02:01Z\tub1\tbuild\tsvc-a\t1\tdeadbeef\n' "$((_mts + 2))" >>"$TMP/state/dispatch-outcomes.tsv"
printf '%s\t2026-11-20T00:02:02Z\tub1\tbuild\tsvc-a\t1\tdeadbeef\n' "$((_mts + 3))" >>"$TMP/state/dispatch-outcomes.tsv"
bash "$Q" enqueue --repo svc-a --ticket ub1 --lane build --task-class build --dir "$TMP/svc-a" --brief "unblock window again" >/dev/null
expect_pass "pump-unblocked-single-fails-no-reblock" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a ub1)" = "done" ] || { echo "NOT OK: ub1 re-blocked after only 2 post-success fails (got [$(row_status svc-a ub1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
rm -f "$TMP/state/dispatch-outcomes.tsv"

# 12h. Finding 9: queued --owner-confirmation reaches the executor argv.
bash "$Q" enqueue --repo svc-a --ticket hc-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "high risk work" --owner-confirmation "org/svc-a#1" >/dev/null
expect_pass "pump-owner-confirmation" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a hc-1)" = "done" ] || { echo "NOT OK: hc-1 should finish (got [$(row_status svc-a hc-1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qxF -- "<--owner-confirmation>" "$PUMP_EXEC_ARGS_LOG" || { echo "NOT OK: exec argv lacks --owner-confirmation flag"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qxF -- "<org/svc-a#1>" "$PUMP_EXEC_ARGS_LOG" || { echo "NOT OK: exec argv lacks --owner-confirmation value"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if grep -qxF -- "<--owner-confirmation>" "$PUMP_EXEC_ARGS_LOG" && grep -qxF -- "<org/svc-a#1>" "$PUMP_EXEC_ARGS_LOG"; then echo "ok: pump-owner-confirmation-argv"; PASS=$((PASS+1)); fi

# 13. No RAM machinery (R2): a near-zero-memory report no longer parks or
#     stops the pump — the drain proceeds normally (no memory floor).
bash "$Q" enqueue --repo svc-a --ticket mem1 --lane build --task-class build --dir "$TMP/svc-a" --brief "low mem drains" >/dev/null
LOWFREE_BIN="$TMP/lowfree-bin"
mkdir -p "$LOWFREE_BIN"
cat >"$LOWFREE_BIN/free" <<'EOF'
#!/usr/bin/env bash
echo "Mem: 16384 0 0 0 0 1"
EOF
chmod +x "$LOWFREE_BIN/free"
expect_pass "pump-low-mem-still-drains" env PATH="$LOWFREE_BIN:$PATH" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a mem1)" = "done" ] || { echo "NOT OK: mem1 should drain done under tiny-memory report (got [$(row_status svc-a mem1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# 14. quota park-on-refusal (M1c, IDEA-004): a crit quota snapshot makes
# the guard re-run refuse (exit 64, 'FAIL: quota'); the pump parks the
# ticket back to queued (no .blocked, exec never runs, this drain does
# not re-pick it) and exits cleanly. A second drain under a fresh
# below-warn snapshot dispatches it and clears .parked.
expect_pass "pump-drain-mem1-leftover" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a mem1)" = "done" ] || { echo "NOT OK: mem1 leftover not drained before quota case (got [$(row_status svc-a mem1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
bash "$Q" enqueue --repo svc-a --ticket quota-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "quota work" >/dev/null
{
  printf '# quota-snapshot\t1\n'
  printf 'ts_epoch\tts_iso\twindow\tpercent\tresets_at\tstatus\n'
  printf '%s\t2026-12-27T00:00:00Z\trolling\t97\t-\tok\n' "$(date +%s)"
} >"$TMP/quota-crit.tsv"
exec_lines_before="$(wc -l <"$PUMP_EXEC_LOG")"
expect_pass "pump-quota-park" env QUOTA_SNAPSHOT_FILE="$TMP/quota-crit.tsv" bash "$PUMP" --root "$TMP"
[ "$(row_status svc-a quota-1)" = "queued" ] || { echo "NOT OK: quota-1 should be parked back to queued (got [$(row_status svc-a quota-1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ -f "$TMP/state/queue/svc-a__quota-1.parked" ] || { echo "NOT OK: quota-1 .parked missing after quota refusal"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "quota" "$TMP/state/queue/svc-a__quota-1.parked" 2>/dev/null || { echo "NOT OK: quota-1 .parked reason lacks quota ([$(cat "$TMP/state/queue/svc-a__quota-1.parked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "crit" "$TMP/state/queue/svc-a__quota-1.parked" 2>/dev/null || { echo "NOT OK: quota-1 .parked reason lacks crit detail"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__quota-1.blocked" ] || { echo "NOT OK: quota-1 wrote .blocked (must park, not block)"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__quota-1.running" ] || { echo "NOT OK: quota-1 .running sidecar survived park"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(wc -l <"$PUMP_EXEC_LOG")" = "$exec_lines_before" ] || { echo "NOT OK: exec ran despite quota refusal"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if grep -q -- "--ticket quota-1" "$PUMP_EXEC_LOG"; then echo "NOT OK: exec stub ran quota-1 under crit quota"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
grep -qF "parked quota-1 (quota):" "$TMP/pump-quota-park.err" 2>/dev/null || { echo "NOT OK: pump-quota-park missing loud parked line:"; cat "$TMP/pump-quota-park.err"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "continuing" "$TMP/pump-quota-park.err" 2>/dev/null || { echo "NOT OK: pump-quota-park parked line lacks 'continuing'"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if [ ! -f "$TMP/state/queue/svc-a__quota-1.brief" ] || [ ! -f "$TMP/state/queue/svc-a__quota-1.args" ]; then echo "NOT OK: quota-1 payloads must survive park"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
echo "ok: pump-quota-park-outcome"; PASS=$((PASS+1))
{
  printf '# quota-snapshot\t1\n'
  printf 'ts_epoch\tts_iso\twindow\tpercent\tresets_at\tstatus\n'
  printf '%s\t2026-12-27T00:00:00Z\trolling\t10\t-\tok\n' "$(date +%s)"
} >"$TMP/quota-low.tsv"
expect_pass "pump-quota-second-drain" env QUOTA_SNAPSHOT_FILE="$TMP/quota-low.tsv" bash "$PUMP" --root "$TMP"
[ "$(row_status svc-a quota-1)" = "done" ] || { echo "NOT OK: quota-1 should dispatch on second drain (got [$(row_status svc-a quota-1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -q -- "--ticket quota-1" "$PUMP_EXEC_LOG" || { echo "NOT OK: exec stub never ran quota-1 on second drain"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__quota-1.parked" ] || { echo "NOT OK: quota-1 .parked survived guard-pass dispatch"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__quota-1.blocked" ] || { echo "NOT OK: quota-1 .blocked exists after dispatch"; FAIL_COUNT=$((FAIL_COUNT+1)); }
echo "ok: pump-quota-second-drain-outcome"; PASS=$((PASS+1))

# 14b. Same-repo drain after park (M1c residual): two svc-a tickets in one
# pump drain under the crit snapshot — A (build lane) is guard-refused on
# quota and parked (queued+.parked, exec never runs), B (build-fallback
# nvidia lane) dispatches in the SAME invocation and finishes done. A park
# must not block the rest of its own repo's queue.
cat >"$TMP/opencode/models/build-fallback.json" <<'EOF'
{"agent": "build", "model": "nvidia/stepfun-ai/step-5-preview", "variant": "high"}
EOF
bash "$Q" enqueue --repo svc-a --ticket quota-samerepo-a --lane build --task-class build --dir "$TMP/svc-a" --brief "parked build work" >/dev/null
bash "$Q" enqueue --repo svc-a --ticket quota-samerepo-b --lane build-fallback --task-class build --dir "$TMP/svc-a" --brief "nvidia fallback work" >/dev/null
expect_pass "pump-quota-same-repo-drain" env QUOTA_SNAPSHOT_FILE="$TMP/quota-crit.tsv" bash "$PUMP" --root "$TMP"
[ "$(row_status svc-a quota-samerepo-a)" = "queued" ] || { echo "NOT OK: quota-samerepo-a should stay queued after quota park (got [$(row_status svc-a quota-samerepo-a)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ -f "$TMP/state/queue/svc-a__quota-samerepo-a.parked" ] || { echo "NOT OK: quota-samerepo-a .parked missing after quota refusal"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "quota" "$TMP/state/queue/svc-a__quota-samerepo-a.parked" 2>/dev/null || { echo "NOT OK: quota-samerepo-a .parked reason lacks quota ([$(cat "$TMP/state/queue/svc-a__quota-samerepo-a.parked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__quota-samerepo-a.blocked" ] || { echo "NOT OK: quota-samerepo-a wrote .blocked (must park, not block)"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if grep -q -- "--ticket quota-samerepo-a" "$PUMP_EXEC_LOG"; then echo "NOT OK: exec stub ran quota-samerepo-a under crit quota"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
[ "$(row_status svc-a quota-samerepo-b)" = "done" ] || { echo "NOT OK: quota-samerepo-b (build-fallback nvidia) should drain done in same pump invocation (got [$(row_status svc-a quota-samerepo-b)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -q -- "--ticket quota-samerepo-b" "$PUMP_EXEC_LOG" || { echo "NOT OK: exec stub never ran quota-samerepo-b"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__quota-samerepo-b.parked" ] || { echo "NOT OK: quota-samerepo-b .parked exists after nvidia dispatch"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__quota-samerepo-b.blocked" ] || { echo "NOT OK: quota-samerepo-b .blocked exists after dispatch"; FAIL_COUNT=$((FAIL_COUNT+1)); }
echo "ok: pump-quota-same-repo-drain-outcome"; PASS=$((PASS+1))

# 14c. token-scope park-on-refusal (G4, extends §14): a fresh FAIL token
# snapshot makes the guard re-run refuse (exit 64, 'FAIL: token-scope ');
# the pump parks the ticket back to queued (no .blocked, exec never runs).
# Drain the §14b leftover first under quota-low (token missing = warn-only).
expect_pass "pump-drain-samerepo-leftover" env QUOTA_SNAPSHOT_FILE="$TMP/quota-low.tsv" bash "$PUMP" --root "$TMP"
[ "$(row_status svc-a quota-samerepo-a)" = "done" ] || { echo "NOT OK: quota-samerepo-a leftover not drained before token case (got [$(row_status svc-a quota-samerepo-a)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
bash "$Q" enqueue --repo svc-a --ticket token-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "token work" >/dev/null
{
  printf '# token-scope\t1\n'
  printf 'ts_epoch\tverdict\tkind\tbad_scopes\n'
  printf '%s\tFAIL\tclassic\tadmin:org\n' "$(date +%s)"
} >"$TMP/token-fail.tsv"
exec_lines_before="$(wc -l <"$PUMP_EXEC_LOG")"
expect_pass "pump-token-park" env QUOTA_SNAPSHOT_FILE="$TMP/quota-low.tsv" TOKEN_SCOPE_SNAPSHOT_FILE="$TMP/token-fail.tsv" bash "$PUMP" --root "$TMP"
[ "$(row_status svc-a token-1)" = "queued" ] || { echo "NOT OK: token-1 should be parked back to queued (got [$(row_status svc-a token-1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ -f "$TMP/state/queue/svc-a__token-1.parked" ] || { echo "NOT OK: token-1 .parked missing after token refusal"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "token-scope" "$TMP/state/queue/svc-a__token-1.parked" 2>/dev/null || { echo "NOT OK: token-1 .parked reason lacks token-scope ([$(cat "$TMP/state/queue/svc-a__token-1.parked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "admin:org" "$TMP/state/queue/svc-a__token-1.parked" 2>/dev/null || { echo "NOT OK: token-1 .parked reason lacks bad-scope detail"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__token-1.blocked" ] || { echo "NOT OK: token-1 wrote .blocked (must park, not block)"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__token-1.running" ] || { echo "NOT OK: token-1 .running sidecar survived park"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(wc -l <"$PUMP_EXEC_LOG")" = "$exec_lines_before" ] || { echo "NOT OK: exec ran despite token refusal"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if grep -q -- "--ticket token-1" "$PUMP_EXEC_LOG"; then echo "NOT OK: exec stub ran token-1 under FAIL token verdict"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
grep -qF "parked token-1 (token-scope):" "$TMP/pump-token-park.err" 2>/dev/null || { echo "NOT OK: pump-token-park missing loud parked line:"; cat "$TMP/pump-token-park.err"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "continuing" "$TMP/pump-token-park.err" 2>/dev/null || { echo "NOT OK: pump-token-park parked line lacks 'continuing'"; FAIL_COUNT=$((FAIL_COUNT+1)); }
echo "ok: pump-token-park-outcome"; PASS=$((PASS+1))
{
  printf '# token-scope\t1\n'
  printf 'ts_epoch\tverdict\tkind\tbad_scopes\n'
  printf '%s\tPASS\tclassic\t-\n' "$(date +%s)"
} >"$TMP/token-pass.tsv"
expect_pass "pump-token-second-drain" env QUOTA_SNAPSHOT_FILE="$TMP/quota-low.tsv" TOKEN_SCOPE_SNAPSHOT_FILE="$TMP/token-pass.tsv" bash "$PUMP" --root "$TMP"
[ "$(row_status svc-a token-1)" = "done" ] || { echo "NOT OK: token-1 should dispatch on second drain (got [$(row_status svc-a token-1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__token-1.parked" ] || { echo "NOT OK: token-1 .parked survived guard-pass dispatch"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__token-1.blocked" ] || { echo "NOT OK: token-1 .blocked exists after dispatch"; FAIL_COUNT=$((FAIL_COUNT+1)); }
echo "ok: pump-token-second-drain-outcome"; PASS=$((PASS+1))

# 15. Uncapped parallel drain (local-only-sessions R2): tickets in
#     DIFFERENT repos overlap (3 repos, proven by stub start/end marks),
#     same-repo tickets stay serial, --max bounds tickets per drain, a
#     sibling failure blocks only its own ticket, ensure-local runs once
#     per drain and stop-local once after the final barrier (only when
#     something spawned). Jobs-record-failure-continues is section 10.
MARKS="$TMP/marks"
mkdir -p "$MARKS"
marks_overlap() { # <ticketA> <ticketB>
  local _s1 _e1 _s2 _e2
  _s1="$(cat "$MARKS/$1.start")"; _e1="$(cat "$MARKS/$1.end")"
  _s2="$(cat "$MARKS/$2.start")"; _e2="$(cat "$MARKS/$2.end")"
  [ "$_s1" -lt "$_e2" ] && [ "$_s2" -lt "$_e1" ]
}
mkdir -p "$TMP/svc-c"
git init -q "$TMP/svc-c" 2>/dev/null
git -C "$TMP/svc-c" config user.email "test@example.com"
git -C "$TMP/svc-c" config user.name "test"
git -C "$TMP/svc-c" config commit.gpgsign false
printf 'x\n' >"$TMP/svc-c/file.txt"
git -C "$TMP/svc-c" add -A
git -C "$TMP/svc-c" commit -qm "init svc-c"
printf 'svc-c|git@example.com:org/svc-c.git\n' >>"$TMP/scripts/workspace.conf"
# 15a. three repos run concurrently (no cap env needed anymore).
bash "$Q" enqueue --repo svc-a --ticket par-a --lane build --task-class build --dir "$TMP/svc-a" --brief "parallel A" >/dev/null
bash "$Q" enqueue --repo svc-b --ticket par-b --lane build --task-class build --dir "$TMP/svc-b" --brief "parallel B" >/dev/null
bash "$Q" enqueue --repo svc-c --ticket par-c --lane build --task-class build --dir "$TMP/svc-c" --brief "parallel C" >/dev/null
PUMP_EXEC_SLEEP=2 PUMP_EXEC_MARK_DIR="$MARKS" expect_pass "pump-par3" bash "$PUMP" --root "$TMP"
for _t in "svc-a par-a" "svc-b par-b" "svc-c par-c"; do
  set -- $_t
  [ "$(row_status "$1" "$2")" = "done" ] || { echo "NOT OK: $2 not done (got [$(row_status "$1" "$2")])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
done
if marks_overlap par-a par-b && marks_overlap par-a par-c && marks_overlap par-b par-c; then echo "ok: pump-par3-all-overlap"; PASS=$((PASS+1)); else echo "NOT OK: par-a/par-b/par-c did not all overlap"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
_maxconc="$(for _t in par-a par-b par-c; do
  printf '%s 1\n' "$(cat "$MARKS/$_t.start")"
  printf '%s -1\n' "$(cat "$MARKS/$_t.end")"
done | sort -n | awk '{ c += $2; if (c > m) m = c } END { print m + 0 }')"
if [ "$_maxconc" = "3" ]; then echo "ok: pump-par3-max-concurrency-3"; PASS=$((PASS+1)); else echo "NOT OK: max concurrency with 3 repos queued was [$_maxconc] (want 3)"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
# 15b. same-repo pair stays serial (running-row skip).
bash "$Q" enqueue --repo svc-a --ticket ser-a --lane build --task-class build --dir "$TMP/svc-a" --brief "serial A" >/dev/null
bash "$Q" enqueue --repo svc-a --ticket ser-b --lane build --task-class build --dir "$TMP/svc-a" --brief "serial B" >/dev/null
PUMP_EXEC_SLEEP=1 PUMP_EXEC_MARK_DIR="$MARKS" expect_pass "pump-same-repo-serial" bash "$PUMP" --root "$TMP"
[ "$(row_status svc-a ser-a)" = "done" ] || { echo "NOT OK: ser-a not done (got [$(row_status svc-a ser-a)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(row_status svc-a ser-b)" = "done" ] || { echo "NOT OK: ser-b not done (got [$(row_status svc-a ser-b)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if marks_overlap ser-a ser-b; then echo "NOT OK: same-repo ser-a/ser-b overlapped"; FAIL_COUNT=$((FAIL_COUNT+1)); else echo "ok: pump-same-repo-serial-no-overlap"; PASS=$((PASS+1)); fi
# 15c. --max bounds tickets per drain: exactly one of two repos finishes.
bash "$Q" enqueue --repo svc-a --ticket max-a --lane build --task-class build --dir "$TMP/svc-a" --brief "max A" >/dev/null
bash "$Q" enqueue --repo svc-b --ticket max-b --lane build --task-class build --dir "$TMP/svc-b" --brief "max B" >/dev/null
expect_pass "pump-max1-bounds-drain" env PUMP_EXEC_SLEEP=1 bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a max-a)" = "done" ] || { echo "NOT OK: max-a should be the one finished under --max 1 (got [$(row_status svc-a max-a)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(row_status svc-b max-b)" = "queued" ] || { echo "NOT OK: max-b should stay queued under --max 1 (got [$(row_status svc-b max-b)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
expect_pass "pump-max-leftover-drains" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-b max-b)" = "done" ] || { echo "NOT OK: max-b leftover not drained (got [$(row_status svc-b max-b)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
# 15c2. rc=2 prepares do not consume --max budget (pre-R2 semantics
#       restored): under a crit quota snapshot the build-lane ticket is
#       guard-parked (rc=2, no spawn) while the build-fallback ticket in
#       the SAME drain still finishes done under --max 1. Under the old
#       finishes+consumed counting the park ate the budget and the
#       fallback ticket stayed queued.
bash "$Q" enqueue --repo svc-a --ticket maxpark-a --lane build --task-class build --dir "$TMP/svc-a" --brief "max park A" >/dev/null
bash "$Q" enqueue --repo svc-b --ticket maxpark-b --lane build-fallback --task-class build --dir "$TMP/svc-b" --brief "max park B fallback" >/dev/null
expect_pass "pump-max1-rc2-does-not-consume" env QUOTA_SNAPSHOT_FILE="$TMP/quota-crit.tsv" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a maxpark-a)" = "queued" ] || { echo "NOT OK: maxpark-a should be parked queued under crit quota (got [$(row_status svc-a maxpark-a)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(row_status svc-b maxpark-b)" = "done" ] || { echo "NOT OK: maxpark-b should finish done same drain under --max 1 despite rc2 park (got [$(row_status svc-b maxpark-b)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if grep -q -- "--ticket maxpark-b" "$PUMP_EXEC_LOG"; then echo "ok: pump-max1-rc2-does-not-consume-outcome"; PASS=$((PASS+1)); else echo "NOT OK: exec stub never ran maxpark-b under --max 1 + crit quota"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
expect_pass "pump-maxpark-leftover-drains" env QUOTA_SNAPSHOT_FILE="$TMP/quota-low.tsv" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a maxpark-a)" = "done" ] || { echo "NOT OK: maxpark-a leftover not drained (got [$(row_status svc-a maxpark-a)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
# 15d. sibling failure isolation: svc-a exec fails (blocked), svc-b finishes.
bash "$Q" enqueue --repo svc-a --ticket sib-fail --lane build --task-class build --dir "$TMP/svc-a" --brief "sibling fail" >/dev/null
bash "$Q" enqueue --repo svc-b --ticket sib-ok --lane build --task-class build --dir "$TMP/svc-b" --brief "sibling ok" >/dev/null
PUMP_STUB_FAIL_TICKET=sib-fail PUMP_EXEC_SLEEP=1 expect_pass "pump-sibling-failure" bash "$PUMP" --root "$TMP"
[ "$(row_status svc-a sib-fail)" = "blocked" ] || { echo "NOT OK: sib-fail should be blocked (got [$(row_status svc-a sib-fail)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(row_status svc-b sib-ok)" = "done" ] || { echo "NOT OK: sib-ok should finish done despite sibling failure (got [$(row_status svc-b sib-ok)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
# 15e. ensure-local once per drain; stop-local once after final barrier
#      (only when >=1 spawned: an empty drain ensures once, stops never).
export PUMP_MODE_COUNT_FILE="$TMP/mode-count.log"
: >"$PUMP_MODE_COUNT_FILE"
bash "$Q" enqueue --repo svc-a --ticket once-a --lane build --task-class build --dir "$TMP/svc-a" --brief "once A" >/dev/null
bash "$Q" enqueue --repo svc-b --ticket once-b --lane build --task-class build --dir "$TMP/svc-b" --brief "once B" >/dev/null
expect_pass "pump-ensure-stop-once" bash "$PUMP" --root "$TMP"
_ensure_n="$(grep -cxF "ensure-local" "$PUMP_MODE_COUNT_FILE" || true)"
_stop_n="$(grep -cxF "stop-local" "$PUMP_MODE_COUNT_FILE" || true)"
if [ "$_ensure_n" = "1" ] && [ "$_stop_n" = "1" ]; then echo "ok: pump-ensure-once-stop-once"; PASS=$((PASS+1)); else echo "NOT OK: ensure/stop counts ensure=$_ensure_n stop=$_stop_n (want 1/1)"; cat "$PUMP_MODE_COUNT_FILE"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
: >"$PUMP_MODE_COUNT_FILE"
expect_pass "pump-empty-drain-ensure-once" bash "$PUMP" --root "$TMP"
_ensure_n="$(grep -cxF "ensure-local" "$PUMP_MODE_COUNT_FILE" || true)"
_stop_n="$(grep -cxF "stop-local" "$PUMP_MODE_COUNT_FILE" || true)"
if [ "$_ensure_n" = "1" ] && [ "$_stop_n" = "0" ]; then echo "ok: pump-empty-ensure-once-no-stop"; PASS=$((PASS+1)); else echo "NOT OK: empty-drain ensure/stop counts ensure=$_ensure_n stop=$_stop_n (want 1/0)"; cat "$PUMP_MODE_COUNT_FILE"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
unset PUMP_MODE_COUNT_FILE

# 16. Quota snapshot refresh before drain (S3): a stale snapshot is
# refreshed by the stub meter (snapshot rewritten fresh) before the
# drain; a failing meter warns and the drain continues fail-open
# (ticket still finishes, stale snapshot left byte-identical).
QREF_SNAP="$TMP/quota-refresh.tsv"
{
  printf '# quota-snapshot\t1\n'
  printf 'ts_epoch\tts_iso\twindow\tpercent\tresets_at\tstatus\n'
  printf '1\t2026-01-01T00:00:00Z\trolling\t97\t-\tok\n'
} >"$QREF_SNAP"
expect_pass "pump-quota-refresh-stale" env QUOTA_SNAPSHOT_FILE="$QREF_SNAP" bash "$PUMP" --root "$TMP"
if awk -F'\t' 'BEGIN { bad = 0 } NR > 2 && $1 == 1 { bad = 1 } END { exit bad }' "$QREF_SNAP"; then echo "ok: pump-quota-refresh-writes-fresh"; PASS=$((PASS+1)); else echo "NOT OK: quota-refresh left stale ts_epoch=1 snapshot"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
if awk -F'\t' '$4 == 10 { found = 1 } END { exit !found }' "$QREF_SNAP"; then echo "ok: pump-quota-refresh-stub-row"; PASS=$((PASS+1)); else echo "NOT OK: refreshed snapshot lacks stub meter row"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
{
  printf '# quota-snapshot\t1\n'
  printf 'ts_epoch\tts_iso\twindow\tpercent\tresets_at\tstatus\n'
  printf '1\t2026-01-01T00:00:00Z\trolling\t97\t-\tok\n'
} >"$QREF_SNAP"
QREF_BEFORE="$(sha256sum "$QREF_SNAP" | cut -d' ' -f1)"
export QUOTA_METER_FAIL_FILE="$TMP/quota-meter-fail"
: >"$QUOTA_METER_FAIL_FILE"
bash "$Q" enqueue --repo svc-a --ticket qref1 --lane build --task-class build --dir "$TMP/svc-a" --brief "meter fail continues" >/dev/null
qref_rc=0
env QUOTA_SNAPSHOT_FILE="$QREF_SNAP" bash "$PUMP" --root "$TMP" --max 1 >"$TMP/pump-quota-meter-fail.out" 2>"$TMP/pump-quota-meter-fail.err" || qref_rc=$?
[ "$qref_rc" = "0" ] || { echo "NOT OK: pump-quota-meter-fail want rc0 fail-open (got $qref_rc)"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if [ "$qref_rc" = "0" ] && grep -qF "WARN" "$TMP/pump-quota-meter-fail.err"; then echo "ok: pump-quota-meter-fail-continues"; PASS=$((PASS+1)); else echo "NOT OK: meter-fail continue lacked rc0+WARN:"; cat "$TMP/pump-quota-meter-fail.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
[ "$(row_status svc-a qref1)" = "done" ] || { echo "NOT OK: qref1 should drain done despite meter fail (got [$(row_status svc-a qref1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
QREF_AFTER="$(sha256sum "$QREF_SNAP" | cut -d' ' -f1)"
[ "$QREF_AFTER" = "$QREF_BEFORE" ] || { echo "NOT OK: failing meter must leave stale snapshot byte-identical"; FAIL_COUNT=$((FAIL_COUNT+1)); }
rm -f "$QUOTA_METER_FAIL_FILE"
unset QUOTA_METER_FAIL_FILE

# 16b. Meter exits 2 (>=80%) / 3 (>=95%) AFTER writing the snapshot are
# success: snapshot fresh, and NO 'refresh failed' warning.
for qcode in 2 3; do
  {
    printf '# quota-snapshot\t1\n'
    printf 'ts_epoch\tts_iso\twindow\tpercent\tresets_at\tstatus\n'
    printf '1\t2026-01-01T00:00:00Z\trolling\t97\t-\tok\n'
  } >"$QREF_SNAP"
  qref_rc=0
  env QUOTA_SNAPSHOT_FILE="$QREF_SNAP" QUOTA_METER_EXIT="$qcode" bash "$PUMP" --root "$TMP" >"$TMP/pump-quota-exit$qcode.out" 2>"$TMP/pump-quota-exit$qcode.err" || qref_rc=$?
  if [ "$qref_rc" = "0" ] && ! grep -qF "refresh failed" "$TMP/pump-quota-exit$qcode.err"; then echo "ok: pump-quota-exit$qcode-no-refresh-failed-warning"; PASS=$((PASS+1)); else echo "NOT OK: meter exit $qcode want rc0 + no 'refresh failed' warning (rc=$qref_rc):"; cat "$TMP/pump-quota-exit$qcode.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
  if awk -F'\t' 'BEGIN { bad = 0 } NR > 2 && $1 == 1 { bad = 1 } END { exit bad }' "$QREF_SNAP"; then echo "ok: pump-quota-exit$qcode-snapshot-fresh"; PASS=$((PASS+1)); else echo "NOT OK: meter exit $qcode left stale ts_epoch=1 snapshot"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
done

# 16c. F06 quota refresh outside the pump lock (v1 step 5): marker-
# synchronized rendezvous (no timing race): the stub meter writes its
# marker then BLOCKS on a wait-file inside the refresh; the test
# creates the wait-file only after a second pump (started while the
# first is provably blocked mid-refresh) has run to completion. The
# second pump must NOT exit 'another pump holds the lock' — its drain
# completing while the first pump is still blocked proves the lock is
# free during refresh.
{
  printf '# quota-snapshot\t1\n'
  printf 'ts_epoch\tts_iso\twindow\tpercent\tresets_at\tstatus\n'
  printf '1\t2026-01-01T00:00:00Z\trolling\t97\t-\tok\n'
} >"$QREF_SNAP"
QREF_MARK="$TMP/quota-refresh-started"
QREF_WAIT="$TMP/quota-refresh-release"
rm -f "$QREF_MARK" "$QREF_WAIT"
env QUOTA_SNAPSHOT_FILE="$QREF_SNAP" QUOTA_METER_MARKER="$QREF_MARK" QUOTA_METER_WAIT_FILE="$QREF_WAIT" \
  bash "$PUMP" --root "$TMP" >"$TMP/pump-quota-lockorder.out" 2>"$TMP/pump-quota-lockorder.err" &
_qref_bg=$!
for _ in $(seq 1 50); do [ -f "$QREF_MARK" ] && break; sleep 0.1; done
if [ -f "$QREF_MARK" ]; then echo "ok: pump-quota-refresh-started-marker"; PASS=$((PASS+1)); else echo "NOT OK: quota refresh marker never appeared"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
# Second pump while the first is blocked mid-refresh (its own stub
# refresh has no wait-file, so it proceeds straight to the lock try).
_qref2_rc=0
env QUOTA_SNAPSHOT_FILE="$QREF_SNAP" bash "$PUMP" --root "$TMP" --max 1 \
  >"$TMP/pump-quota-lockorder2.out" 2>"$TMP/pump-quota-lockorder2.err" || _qref2_rc=$?
case "$(cat "$TMP/pump-quota-lockorder2.out" "$TMP/pump-quota-lockorder2.err" 2>/dev/null)" in
  *"another pump holds the lock"*) echo "NOT OK: second pump lock-blocked during quota refresh"; FAIL_COUNT=$((FAIL_COUNT+1)) ;;
  *) if [ "$_qref2_rc" = "0" ]; then echo "ok: pump-quota-refresh-outside-lock"; PASS=$((PASS+1)); else echo "NOT OK: second pump during refresh rc=$_qref2_rc:"; cat "$TMP/pump-quota-lockorder2.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi ;;
esac
# Release the first pump only now (second pump complete): deterministic.
: >"$QREF_WAIT"
_qref_bg_rc=0
wait "$_qref_bg" || _qref_bg_rc=$?
[ "$_qref_bg_rc" = "0" ] || { echo "NOT OK: blocked-refresh pump rc=$_qref_bg_rc (want 0)"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# Wait-n ordering (sonnet-audit S5/E1): the fast repo ticket is
# FINALIZED (row done) while the hang ticket's executor still sleeps —
# impossible under the old wait-all barrier.
bash "$Q" enqueue --repo svc-a --ticket waitn-hang --lane build --task-class build --dir "$TMP/svc-a" --brief "hang repo work" >/dev/null
bash "$Q" enqueue --repo svc-b --ticket waitn-fast --lane build --task-class build --dir "$TMP/svc-b" --brief "fast repo work" >/dev/null
MARKS_WN="$TMP/marks-waitn"; mkdir -p "$MARKS_WN"
PUMP_EXEC_SLEEP_TICKET=waitn-hang PUMP_EXEC_SLEEP_TICKET_SECS=3 PUMP_EXEC_MARK_DIR="$MARKS_WN" bash "$PUMP" --root "$TMP" >/dev/null 2>"$TMP/waitn.err" &
_wn_pid=$!
_fast_early=0
for _try in $(seq 1 40); do
  [ -f "$MARKS_WN/waitn-hang.end" ] && break
  if [ "$(row_status svc-b waitn-fast)" = "done" ]; then _fast_early=1; break; fi
  sleep 0.2
done
wait "$_wn_pid"; _wn_rc=$?
if [ "$_wn_rc" -eq 0 ] && [ "$_fast_early" -eq 1 ] \
    && [ "$(row_status svc-a waitn-hang)" = "done" ] && [ "$(row_status svc-b waitn-fast)" = "done" ]; then
  echo "ok: pump-waitn-fast-finalized-before-hang-ends"; PASS=$((PASS+1))
else
  echo "NOT OK: pump wait-n rc=$_wn_rc fast_early=$_fast_early hang=[$(row_status svc-a waitn-hang)] fast=[$(row_status svc-b waitn-fast)]"; cat "$TMP/waitn.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# wait-n capability (S5 fix): pump_wait_n_supported version gate.
# BASH_VERSINFO is readonly on bash 5.x, so assignment may be refused:
# then assert current-bash support + threshold constants by grep.
_ws_probe="$( ( . "$HERE/pump-queue.sh"; BASH_VERSINFO=(4 4) 2>/dev/null; printf '%s' "${BASH_VERSINFO[0]}" ) 2>/dev/null || true)"
if [ "$_ws_probe" = "4" ]; then
  # shellcheck disable=SC2206 # numeric literals, intentional splitting
  _wsup_ver() { ( . "$HERE/pump-queue.sh"; BASH_VERSINFO=($1 $2); pump_wait_n_supported ) >/dev/null 2>&1; }
  if _wsup_ver 4 4; then echo "NOT OK: waitn-supported-4-4-false"; FAIL_COUNT=$((FAIL_COUNT+1)); else echo "ok: waitn-supported-4-4-false"; PASS=$((PASS+1)); fi
  if _wsup_ver 5 0; then echo "NOT OK: waitn-supported-5-0-false"; FAIL_COUNT=$((FAIL_COUNT+1)); else echo "ok: waitn-supported-5-0-false"; PASS=$((PASS+1)); fi
  if _wsup_ver 5 1; then echo "ok: waitn-supported-5-1-true"; PASS=$((PASS+1)); else echo "NOT OK: waitn-supported-5-1-true"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
  if _wsup_ver 5 2; then echo "ok: waitn-supported-5-2-true"; PASS=$((PASS+1)); else echo "NOT OK: waitn-supported-5-2-true"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
else
  if ( . "$HERE/pump-queue.sh"; pump_wait_n_supported ) >/dev/null 2>&1; then
    echo "ok: waitn-supported-current-bash"; PASS=$((PASS+1))
  else
    echo "NOT OK: waitn-supported-current-bash"; FAIL_COUNT=$((FAIL_COUNT+1))
  fi
  if grep -qF 'BASH_VERSINFO[0]' "$HERE/pump-queue.sh" && grep -qF '"$_maj" -gt 5' "$HERE/pump-queue.sh" && grep -qF '"$_min" -ge 1' "$HERE/pump-queue.sh"; then
    echo "ok: waitn-threshold-constants"; PASS=$((PASS+1))
  else
    echo "NOT OK: waitn-threshold-constants"; FAIL_COUNT=$((FAIL_COUNT+1))
  fi
fi

# 17. v1 step 7 loop fixes (C4/E4/PF5 black-box).
# Recorded semantics: review_rounds = review evaluations incl. initial
# (repair happy path: 2 reviews, 1 repair); repair_rounds = BUILD repair
# dispatches (max 2).
svc_a_reset() { git -C "$TMP/svc-a" checkout -q -- . 2>/dev/null || true; git -C "$TMP/svc-a" checkout -q master 2>/dev/null || git -C "$TMP/svc-a" checkout -q main 2>/dev/null || true; git -C "$TMP/svc-a" checkout -q -- file.txt 2>/dev/null || true; rm -f "$TMP/svc-a/partial.txt" "$TMP/svc-a/repair-marker.txt" 2>/dev/null || true; }
mkdir -p "$TMP/glclean"; printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/glclean/gitleaks"; chmod +x "$TMP/glclean/gitleaks"; export PATH="$TMP/glclean:$PATH" # restore-gate gitleaks stub for section 17/18
lane_count() { awk -v l="$2" -v t="$1" -v pat="--lane $2 " -v tpat="--ticket $1 " 'index($0,pat) && index($0,tpat) {c++} END {print c+0}' "$PUMP_EXEC_LOG"; }
svc_a_reset
git -C "$TMP/svc-a" checkout -q -- file.txt 2>/dev/null || true
rm -f "$TMP/svc-a/partial.txt" "$TMP/svc-a/repair-marker.txt" 2>/dev/null || true
# 17a. C4: initial build done; review round 1 rejects (findings), repair
# build writes repair-marker, review round 2 approves -> done.
bash "$Q" enqueue --repo svc-a --ticket c4-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "build c4 work" >/dev/null
expect_pass "pump-c4-initial-build" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a c4-1)" = "done" ] || { echo "NOT OK: c4-1 initial build not done (got [$(row_status svc-a c4-1)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
bash "$Q" enqueue --repo svc-a --ticket c4-1 --lane review --task-class review --dir "$TMP/svc-a" --brief "Scope: svc-a file.txt
review c4 work" >/dev/null
export PUMP_STUB_REVIEW_DIR="$TMP/review-state"; mkdir -p "$PUMP_STUB_REVIEW_DIR"
export PUMP_STUB_REPAIR_BRIEF_FILE="$TMP/c4-repair-brief.txt"
PUMP_REVIEW_MODE=reject-first expect_pass "pump-c4-repair-loop" bash "$PUMP" --root "$TMP" --max 1
unset PUMP_STUB_REPAIR_BRIEF_FILE
[ "$(row_status svc-a c4-1)" = "done" ] || { echo "NOT OK: c4-1 should be done after repair+approve (got [$(row_status svc-a c4-1)] blocked=[$(cat "$TMP/state/queue/svc-a__c4-1.blocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if [ "$(lane_count c4-1 build)" = "2" ] && [ "$(lane_count c4-1 review)" = "2" ]; then echo "ok: pump-c4-spawn-counts builds=2 reviews=2"; PASS=$((PASS+1)); else echo "NOT OK: c4-1 spawn counts build=[$(lane_count c4-1 build)] review=[$(lane_count c4-1 review)] (want 2/2)"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
git -C "$TMP/svc-a" show "opencode/c4-1:repair-marker.txt" >/dev/null 2>&1 && echo "ok: pump-c4-repair-marker-on-branch" || { echo "NOT OK: c4-1 repair-marker missing on branch"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if grep -qF "review_rounds=2 repair_rounds=1" "$TMP/state/runs/svc-a__c4-1/last-run.txt" 2>/dev/null && grep -qF "review_rounds=2 repair_rounds=1" "$TMP/state/runs/svc-a__c4-1/finalize-evidence.txt" 2>/dev/null; then echo "ok: pump-c4-rounds-evidence"; PASS=$((PASS+1)); else echo "NOT OK: c4-1 rounds evidence missing (last-run=[$(cat "$TMP/state/runs/svc-a__c4-1/last-run.txt" 2>/dev/null | tail -5)])"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
if grep -qF "must-fix-alpha" "$TMP/c4-repair-brief.txt" 2>/dev/null && grep -qF "should-fix-beta" "$TMP/c4-repair-brief.txt" 2>/dev/null && ! grep -qF "SABO_RESULT" "$TMP/c4-repair-brief.txt" 2>/dev/null && ! grep -qF "SABO_FILE" "$TMP/c4-repair-brief.txt" 2>/dev/null; then echo "ok: pump-c4-findings-extracted-markers-stripped"; PASS=$((PASS+1)); else echo "NOT OK: c4-1 repair brief findings/marker-strip wrong ([$(cat "$TMP/c4-repair-brief.txt" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
# 17b. C4 exhausted: reviews keep rejecting after 2 repairs -> blocked not done.
svc_a_reset
bash "$Q" enqueue --repo svc-a --ticket c4-2 --lane build --task-class build --dir "$TMP/svc-a" --brief "build c4-2 work" >/dev/null
expect_pass "pump-c4x-initial-build" bash "$PUMP" --root "$TMP" --max 1
bash "$Q" enqueue --repo svc-a --ticket c4-2 --lane review --task-class review --dir "$TMP/svc-a" --brief "Scope: svc-a file.txt
review c4-2 work" >/dev/null
PUMP_REVIEW_MODE=always-reject expect_pass "pump-c4-exhausted" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a c4-2)" = "blocked" ] || { echo "NOT OK: c4-2 should be blocked not done (got [$(row_status svc-a c4-2)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "review rejected after 2 repair rounds" "$TMP/state/queue/svc-a__c4-2.blocked" 2>/dev/null && grep -qF "review_rounds=3 repair_rounds=2" "$TMP/state/runs/svc-a__c4-2/last-run.txt" 2>/dev/null && echo "ok: pump-c4-exhausted-evidence" || { echo "NOT OK: c4-2 exhausted evidence wrong (blocked=[$(cat "$TMP/state/queue/svc-a__c4-2.blocked" 2>/dev/null)] last-run-tail=[$(tail -5 "$TMP/state/runs/svc-a__c4-2/last-run.txt" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if [ "$(lane_count c4-2 build)" = "3" ] && [ "$(lane_count c4-2 review)" = "3" ]; then echo "ok: pump-c4-exhausted-counts builds=3 reviews=3"; PASS=$((PASS+1)); else echo "NOT OK: c4-2 counts build=[$(lane_count c4-2 build)] review=[$(lane_count c4-2 review)] (want 3/3)"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
# 17c. C4 unverified review: mechanic loss, no repair loop, blocked.
bash "$Q" enqueue --repo svc-a --ticket c4-3 --lane review --task-class review --dir "$TMP/svc-a" --brief "Scope: svc-a file.txt
review c4-3 work" >/dev/null
PUMP_REVIEW_MODE=unverified expect_pass "pump-c4-unverified" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a c4-3)" = "blocked" ] || { echo "NOT OK: c4-3 unverified should block not done (got [$(row_status svc-a c4-3)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if [ "$(lane_count c4-3 build)" = "0" ] && [ "$(lane_count c4-3 review)" = "1" ] && grep -qF "review outcome unverified" "$TMP/state/queue/svc-a__c4-3.blocked" 2>/dev/null && grep -qF "review_mechanic_loss=1" "$TMP/state/runs/svc-a__c4-3/last-run.txt" 2>/dev/null; then echo "ok: pump-c4-unverified-no-repair"; PASS=$((PASS+1)); else echo "NOT OK: c4-3 unverified wrong build=[$(lane_count c4-3 build)] review=[$(lane_count c4-3 review)] blocked=[$(cat "$TMP/state/queue/svc-a__c4-3.blocked" 2>/dev/null)]"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
unset PUMP_STUB_REVIEW_DIR PUMP_REVIEW_MODE
svc_a_reset
# 17d. E4: provider failure on build (dirty partial work) -> stash preserved,
# build-fallback once succeeds -> done via fallback.
bash "$Q" enqueue --repo svc-a --ticket e4-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "provider fail work" >/dev/null
PUMP_STUB_PROVIDER_FAIL_LANES=build PUMP_STUB_PROVIDER_DIRTY=1 expect_pass "pump-e4-provider-fallback" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a e4-1)" = "done" ] || { echo "NOT OK: e4-1 should be done via fallback (got [$(row_status svc-a e4-1)] blocked=[$(cat "$TMP/state/queue/svc-a__e4-1.blocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if [ "$(lane_count e4-1 build)" = "1" ] && [ "$(lane_count e4-1 build-fallback)" = "1" ] && grep -q '^fallback_attempted=1 fallback_lane=build-fallback' "$TMP/state/runs/svc-a__e4-1/provider-fallback.txt" 2>/dev/null && grep -q '^fallback_outcome=ok' "$TMP/state/runs/svc-a__e4-1/provider-fallback.txt" 2>/dev/null && ! grep -q 'stash=none' "$TMP/state/runs/svc-a__e4-1/provider-fallback.txt" 2>/dev/null && grep -qE '^restored_stash=[0-9a-f]{40}$' "$TMP/state/runs/svc-a__e4-1/provider-fallback.txt" 2>/dev/null && git -C "$TMP/svc-a" stash list 2>/dev/null | grep -qF "provider-fallback" && git -C "$TMP/svc-a" show "opencode/e4-1:partial.txt" 2>/dev/null | grep -qF "partial work"; then echo "ok: pump-e4-fallback-once-stash-preserved-restored"; PASS=$((PASS+1)); else echo "NOT OK: e4-1 fallback evidence/stash wrong (build=[$(lane_count e4-1 build)] fb=[$(lane_count e4-1 build-fallback)] ev=[$(cat "$TMP/state/runs/svc-a__e4-1/provider-fallback.txt" 2>/dev/null)] stash=[$(git -C "$TMP/svc-a" stash list 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
svc_a_reset
# 17e. E4 both lanes provider-fail -> blocked, fallback attempted exactly once.
bash "$Q" enqueue --repo svc-a --ticket e4-2 --lane build --task-class build --dir "$TMP/svc-a" --brief "both fail work" >/dev/null
PUMP_STUB_PROVIDER_FAIL_LANES="build build-fallback" expect_pass "pump-e4-both-fail" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a e4-2)" = "blocked" ] || { echo "NOT OK: e4-2 should be blocked (got [$(row_status svc-a e4-2)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if [ "$(lane_count e4-2 build-fallback)" = "1" ] && grep -q '^fallback_outcome=failed' "$TMP/state/runs/svc-a__e4-2/provider-fallback.txt" 2>/dev/null && [ "$(grep -c '^fallback_attempted=1' "$TMP/state/runs/svc-a__e4-2/provider-fallback.txt" 2>/dev/null)" = "1" ]; then echo "ok: pump-e4-both-fail-once"; PASS=$((PASS+1)); else echo "NOT OK: e4-2 fallback-once wrong fb=[$(lane_count e4-2 build-fallback)] ev=[$(cat "$TMP/state/runs/svc-a__e4-2/provider-fallback.txt" 2>/dev/null)]"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
# 17f. E4 business failure (verify fail): fallback NEVER invoked.
bash "$Q" enqueue --repo svc-a --ticket e4-3 --lane build --task-class build --dir "$TMP/svc-a" --brief "verify fail work" >/dev/null
PUMP_STUB_VERIFY_FAIL_TICKET=e4-3 expect_pass "pump-e4-business-no-fallback" bash "$PUMP" --root "$TMP" --max 1
[ "$(row_status svc-a e4-3)" = "blocked" ] || { echo "NOT OK: e4-3 should be blocked (got [$(row_status svc-a e4-3)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if [ "$(lane_count e4-3 build-fallback)" = "0" ] && [ ! -f "$TMP/state/runs/svc-a__e4-3/provider-fallback.txt" ]; then echo "ok: pump-e4-business-no-fallback"; PASS=$((PASS+1)); else echo "NOT OK: e4-3 fallback invoked on business failure fb=[$(lane_count e4-3 build-fallback)]"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
# 17g. PF5 queue level: svc-a fixture has NO origin -> done + local_only evidence.
svc_a_reset
bash "$Q" enqueue --repo svc-a --ticket pf5-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "local only queue work" >/dev/null
expect_pass "pump-pf5-local-only" bash "$PUMP" --root "$TMP" --max 1
if [ "$(row_status svc-a pf5-1)" = "done" ] && grep -qF "local_only=1 result=local commit only" "$TMP/state/runs/svc-a__pf5-1/last-run.txt" 2>/dev/null; then echo "ok: pump-pf5-local-only-done-evidence"; PASS=$((PASS+1)); else echo "NOT OK: pf5-1 queue status/evidence wrong status=[$(row_status svc-a pf5-1)] last-run=[$(cat "$TMP/state/runs/svc-a__pf5-1/last-run.txt" 2>/dev/null)]"; FAIL_COUNT=$((FAIL_COUNT+1)); fi

# 17h. MUST2: unverified review with provider-phrase text + real rc1 ->
# mechanic-loss block FIRST; fallback never invoked, no repair build.
export PUMP_STUB_REVIEW_DIR="$TMP/review-state"; mkdir -p "$PUMP_STUB_REVIEW_DIR"
svc_a_reset
bash "$Q" enqueue --repo svc-a --ticket e4uv-1 --lane review --task-class review --dir "$TMP/svc-a" --brief "Scope: svc-a file.txt
review unverified provider phrase" >/dev/null
PUMP_REVIEW_MODE=unverified-provider expect_pass "pump-must2-unverified-first" bash "$PUMP" --root "$TMP" --max 1
if [ "$(row_status svc-a e4uv-1)" = "blocked" ] && grep -qF "review outcome unverified" "$TMP/state/queue/svc-a__e4uv-1.blocked" 2>/dev/null && grep -qF "review_mechanic_loss=1" "$TMP/state/runs/svc-a__e4uv-1/last-run.txt" 2>/dev/null && [ "$(lane_count e4uv-1 build)" = "0" ] && [ "$(lane_count e4uv-1 review-fallback)" = "0" ] && [ "$(lane_count e4uv-1 review)" = "1" ] && [ ! -f "$TMP/state/runs/svc-a__e4uv-1/provider-fallback.txt" ]; then echo "ok: pump-must2-unverified-no-fallback"; PASS=$((PASS+1)); else echo "NOT OK: e4uv-1 wrong status=[$(row_status svc-a e4uv-1)] blocked=[$(cat "$TMP/state/queue/svc-a__e4uv-1.blocked" 2>/dev/null)] build=[$(lane_count e4uv-1 build)] fb=[$(lane_count e4uv-1 review-fallback)]"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
# 17i. MUST1: same ticket name in two repos — seeded rejected row bound
# to svc-a head A must win over the LATER ok row bound to svc-b head B.
svc_a_reset
bash "$Q" enqueue --repo svc-a --ticket mx-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "mx svc-a build" >/dev/null
expect_pass "pump-must1-build-a" bash "$PUMP" --root "$TMP" --max 1
bash "$Q" enqueue --repo svc-b --ticket mx-1 --lane build --task-class build --dir "$TMP/svc-b" --brief "mx svc-b build" >/dev/null
expect_pass "pump-must1-build-b" bash "$PUMP" --root "$TMP" --max 1
_headA="$(git -C "$TMP/svc-a" rev-parse refs/heads/opencode/mx-1 2>/dev/null || true)"
_headB="$(git -C "$TMP/svc-b" rev-parse refs/heads/opencode/mx-1 2>/dev/null || true)"
{ [ -f "$TMP/state/review-outcomes.tsv" ] || printf 'ts_epoch\tts_iso\tticket\thead_sha\toutcome\tmodel\tlane\tevidence_class\n' >"$TMP/state/review-outcomes.tsv"; }
printf '%s\t%s\tmx-1\t%s\trejected\tm\treview\tmarker\n' "$(date +%s)" "$(date -u +%FT%TZ)" "$_headA" >>"$TMP/state/review-outcomes.tsv"
printf '%s\t%s\tmx-1\t%s\tok\tm\treview\tmarker\n' "$(date +%s)" "$(date -u +%FT%TZ)" "$_headB" >>"$TMP/state/review-outcomes.tsv"
svc_a_reset
bash "$Q" enqueue --repo svc-a --ticket mx-1 --lane review --task-class review --dir "$TMP/svc-a" --brief "Scope: svc-a file.txt
review mx cross repo" >/dev/null
PUMP_REVIEW_MODE=reject-seeded expect_pass "pump-must1-head-identity" bash "$PUMP" --root "$TMP" --max 1
if [ -n "$_headA" ] && [ -n "$_headB" ] && [ "$_headA" != "$_headB" ] && [ "$(row_status svc-a mx-1)" = "done" ] && [ "$(lane_count mx-1 build)" = "3" ] && git -C "$TMP/svc-a" show "opencode/mx-1:repair-marker.txt" >/dev/null 2>&1; then echo "ok: pump-must1-repo-head-identity"; PASS=$((PASS+1)); else echo "NOT OK: mx-1 cross-repo wrong status=[$(row_status svc-a mx-1)] builds=[$(lane_count mx-1 build)] headA=[${_headA:0:8}] headB=[${_headB:0:8}] blocked=[$(cat "$TMP/state/queue/svc-a__mx-1.blocked" 2>/dev/null)]"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
# 17j. MUST3: fallback guard cleared per queue run — e4-2 (both-fail,
# blocked) requeued runs provider-fail again and fallback is retried.
svc_a_reset
bash "$Q" unblock --repo svc-a --ticket e4-2 >/dev/null 2>&1 || { bash "$Q" enqueue --repo svc-a --ticket e4-2 --lane build --task-class build --dir "$TMP/svc-a" --brief "both fail work retry" >/dev/null; }
PUMP_STUB_PROVIDER_FAIL_LANES="build build-fallback" expect_pass "pump-must3-guard-cleared" bash "$PUMP" --root "$TMP" --max 1
if [ "$(lane_count e4-2 build-fallback)" = "2" ] && [ "$(row_status svc-a e4-2)" = "blocked" ] && grep -q '^fallback_attempted=1' "$TMP/state/runs/svc-a__e4-2/provider-fallback.txt" 2>/dev/null; then echo "ok: pump-must3-fallback-retried-after-requeue"; PASS=$((PASS+1)); else echo "NOT OK: e4-2 retry wrong fb=[$(lane_count e4-2 build-fallback)] status=[$(row_status svc-a e4-2)] ev=[$(cat "$TMP/state/runs/svc-a__e4-2/provider-fallback.txt" 2>/dev/null)]"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
unset PUMP_STUB_REVIEW_DIR
# 17k. REAL wrapper path (MUST4/SHOULD5/SHOULD6): real opencode-exec +
# stub agent. Repo base is `develop` (no main), no origin. Build stub
# makes a dirty partial edit, prints a provider error to stderr and
# exits 7 -> wrapper capture (spawn-output.txt) + dirty-finish stash ->
# pump restores the stash into the fallback checkout (committed) ->
# fallback stub SEES partial.txt, completes -> done (local-only commit).
REAL="$TMP/realroot"; mkdir -p "$REAL/scripts" "$REAL/opencode/models" "$REAL/svc-real"
for _f in opencode-exec.sh main-dir.sh check-brief-secrets.sh check-brief-risk.sh brief-fence.sh trust-preamble.txt check-review-model.sh delivery-receipt.sh conf-lib.sh model-proxy.py dispatch-rules.sh secret-registry.sh owner-confirm.sh scripted-commit.sh env-lib.sh ledger-lib.sh queue-lib.sh exec-facts.sh exec-sync.sh exec-outcome.sh exec-spawn.sh queue-pump.sh pump-queue.sh pump-prepare.sh pump-finalize.sh repo-queue.sh queue-supervisor.sh dispatch-guard.sh; do cp "$HERE/$_f" "$REAL/scripts/$_f"; done
cp "$TMP/scripts/executor-mode.sh" "$TMP/scripts/orchestrator-jobs.sh" "$TMP/scripts/orchestrator-jobs.real.sh" "$TMP/scripts/quota-meter.sh" "$REAL/scripts/"
cp "$TMP/routing.json" "$REAL/routing.json"
cp "$TMP/opencode/models/build.json" "$TMP/opencode/models/build-fallback.json" "$TMP/opencode/models/review.json" "$REAL/opencode/models/"
printf 'svc-real|bare.git\n# VERIFY_CMD_SVC_REAL=true\n' >"$REAL/scripts/workspace.conf"
printf '{}' >"$TMP/real-auth.json"
mkdir -p "$TMP/glclean2"; printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/glclean2/gitleaks"; chmod +x "$TMP/glclean2/gitleaks"
cat >"$TMP/real-agent.sh" <<'REALAGENT'
#!/usr/bin/env bash
printf '%s %s\n' "${OPENCODE_LANE:-?}" "${OPENCODE_TICKET:-?}" >>"${REAL_AGENT_LOG:?missing REAL_AGENT_LOG}"
case "${OPENCODE_LANE:-}" in
  build)
    if [ -n "${REAL_AGENT_SUCCEED:-}" ]; then printf 'real-work\n' >>file.txt; exit 0; fi
    printf 'partial-build-work\n' >partial.txt
    if [ -n "${REAL_AGENT_SECRET:-}" ]; then printf 'TOKEN=notreal\n' >.env; fi
    echo "provider error: connection reset by peer (HTTP 429)" >&2
    exit 7 ;;
  build-fallback)
    if [ -f partial.txt ]; then printf '%s' "$(cat partial.txt)" >"${REAL_SEEN_FILE:?missing REAL_SEEN_FILE}"; else printf 'MISSING' >"$REAL_SEEN_FILE"; fi
    printf 'fallback-work\n' >>file.txt; exit 0 ;;
  *) exit 0 ;;
esac
REALAGENT
chmod +x "$TMP/real-agent.sh"
git init -q -b develop "$REAL/svc-real" 2>/dev/null || git init -q "$REAL/svc-real"
git -C "$REAL/svc-real" config user.email "test@example.com"; git -C "$REAL/svc-real" config user.name "test"; git -C "$REAL/svc-real" config commit.gpgsign false
git -C "$REAL/svc-real" branch -M develop 2>/dev/null || true
printf 'x\n' >"$REAL/svc-real/file.txt"; git -C "$REAL/svc-real" add -A; git -C "$REAL/svc-real" commit -qm "init develop"
export REAL_AGENT_LOG="$TMP/real-agent.log"; export REAL_SEEN_FILE="$TMP/real-seen.txt"
: >"$REAL_AGENT_LOG"; rm -f "$REAL_SEEN_FILE"
_export_path_save="$PATH"; export PATH="$TMP/glclean2:$PATH"
export OPENCODE_BIN="$TMP/real-agent.sh" OPENCODE_AUTH_FILE="$TMP/real-auth.json"
REPO_QUEUE_STATE="$REAL/state" bash "$REAL/scripts/repo-queue.sh" enqueue --repo svc-real --ticket real-1 --lane build --task-class build --dir "$REAL/svc-real" --brief "real wrapper provider work (connection may reset)" >/dev/null
real_rc=0; DISPATCH_GUARD_ROOT="$REAL" bash "$REAL/scripts/queue-pump.sh" --root "$REAL" --state "$REAL/state" --max 1 >"$TMP/real-pump.out" 2>"$TMP/real-pump.err" || real_rc=$?
_real_status="$(REPO_QUEUE_STATE="$REAL/state" bash "$REAL/scripts/repo-queue.sh" list 2>/dev/null | awk -F'\t' '$2=="real-1"{print $5}')"
_real_fb_count="$(awk '$1=="build-fallback" && $2=="real-1"{c++} END{print c+0}' "$REAL_AGENT_LOG")"
_real_ref="$(grep '^restored_stash=' "$REAL/state/runs/svc-real__real-1/provider-fallback.txt" 2>/dev/null | cut -d= -f2 || true)"
if [ "$real_rc" = "0" ] && [ "$_real_status" = "done" ] && [ "$_real_fb_count" = "1" ] && grep -qF "partial-build-work" "$REAL_SEEN_FILE" 2>/dev/null && grep -qF 'stash_source=wrapper-dirty-finish' "$REAL/state/runs/svc-real__real-1/provider-fallback.txt" 2>/dev/null && grep -qE '^restored_stash=[0-9a-f]{40}$' "$REAL/state/runs/svc-real__real-1/provider-fallback.txt" 2>/dev/null && [ -n "$_real_ref" ] && grep -qF "restored:$_real_ref" "$REAL/state/dirty-finishes.tsv" 2>/dev/null && grep -qF "Resolved: provider-fallback restore committed stash $_real_ref" "$REAL/state/tickets/svc-real__real-1-dirty-finish.md" 2>/dev/null && git -C "$REAL/svc-real" show "opencode/real-1:partial.txt" 2>/dev/null | grep -qF "partial-build-work" && grep -qF "local_only=1" "$REAL/state/runs/svc-real__real-1/last-run.txt" 2>/dev/null; then echo "ok: pump-realpath-stash-restore-develop-base"; PASS=$((PASS+1)); else echo "NOT OK: real-1 wrong rc=$real_rc status=[$_real_status] fb=$_real_fb_count seen=[$(cat "$REAL_SEEN_FILE" 2>/dev/null)] ref=[$_real_ref] ev=[$(cat "$REAL/state/runs/svc-real__real-1/provider-fallback.txt" 2>/dev/null)] blocked=[$(cat "$REAL/state/queue/svc-real__real-1.blocked" 2>/dev/null)]"; tail -20 "$TMP/real-pump.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
# SHOULD5 business phrase: brief contains "connection reset" but the run
# SUCCEEDS (rc0) -> no fallback, done.
export REAL_AGENT_SUCCEED=1
REPO_QUEUE_STATE="$REAL/state" bash "$REAL/scripts/repo-queue.sh" enqueue --repo svc-real --ticket real-2 --lane build --task-class build --dir "$REAL/svc-real" --brief "handle connection reset gracefully in code" >/dev/null
real_rc=0; DISPATCH_GUARD_ROOT="$REAL" bash "$REAL/scripts/queue-pump.sh" --root "$REAL" --state "$REAL/state" --max 1 >"$TMP/real-pump2.out" 2>"$TMP/real-pump2.err" || real_rc=$?
_real2_status="$(REPO_QUEUE_STATE="$REAL/state" bash "$REAL/scripts/repo-queue.sh" list 2>/dev/null | awk -F'\t' '$2=="real-2"{print $5}')"
_real2_fb="$(awk '$1=="build-fallback" && $2=="real-2"{c++} END{print c+0}' "$REAL_AGENT_LOG")"
if [ "$real_rc" = "0" ] && [ "$_real2_status" = "done" ] && [ "$_real2_fb" = "0" ] && [ ! -f "$REAL/state/runs/svc-real__real-2/provider-fallback.txt" ]; then echo "ok: pump-realpath-phrase-no-fallback-on-success"; PASS=$((PASS+1)); else echo "NOT OK: real-2 wrong rc=$real_rc status=[$_real2_status] fb=$_real2_fb"; tail -20 "$TMP/real-pump2.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
# 17l. MUST2 branch restoration (real wrapper path): stashed .env ->
# restore blocked:secret-path, checkout BACK on the pre-restore branch
# (develop, where the wrapper's dirty-finish left it), stash preserved,
# fallback never dispatched.
unset REAL_AGENT_SUCCEED; export REAL_AGENT_SECRET=1
REPO_QUEUE_STATE="$REAL/state" bash "$REAL/scripts/repo-queue.sh" enqueue --repo svc-real --ticket real-3 --lane build --task-class build --dir "$REAL/svc-real" --brief "real secret restore work" >/dev/null
real_rc=0; DISPATCH_GUARD_ROOT="$REAL" bash "$REAL/scripts/queue-pump.sh" --root "$REAL" --state "$REAL/state" --max 1 >"$TMP/real-pump3.out" 2>"$TMP/real-pump3.err" || real_rc=$?
_real3_status="$(REPO_QUEUE_STATE="$REAL/state" bash "$REAL/scripts/repo-queue.sh" list 2>/dev/null | awk -F'\t' '$2=="real-3"{print $5}')"
_real3_fb="$(awk '$1=="build-fallback" && $2=="real-3"{c++} END{print c+0}' "$REAL_AGENT_LOG")"
_real3_stash="$(grep -o 'stash=[0-9a-f][0-9a-f]*' "$REAL/state/runs/svc-real__real-3/provider-fallback.txt" 2>/dev/null | head -n 1 | cut -d= -f2 || true)"
if [ "$real_rc" = "0" ] && [ "$_real3_status" = "blocked" ] && grep -qF "restored_stash=blocked:secret-path" "$REAL/state/runs/svc-real__real-3/provider-fallback.txt" 2>/dev/null && [ "$_real3_fb" = "0" ] && [ "$(git -C "$REAL/svc-real" branch --show-current 2>/dev/null)" = "develop" ] && [ -n "$_real3_stash" ] && git -C "$REAL/svc-real" rev-parse --verify --quiet "${_real3_stash}^{commit}" >/dev/null 2>&1 && ! git -C "$REAL/svc-real" ls-tree -r --name-only "opencode/real-3" 2>/dev/null | grep -qxF ".env"; then echo "ok: pump-realpath-blocked-restore-branch-back"; PASS=$((PASS+1)); else echo "NOT OK: real-3 wrong rc=$real_rc status=[$_real3_status] fb=$_real3_fb branch=[$(git -C "$REAL/svc-real" branch --show-current 2>/dev/null)] stash=[$_real3_stash] ev=[$(cat "$REAL/state/runs/svc-real__real-3/provider-fallback.txt" 2>/dev/null)] blocked=[$(cat "$REAL/state/queue/svc-real__real-3.blocked" 2>/dev/null)]"; tail -20 "$TMP/real-pump3.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
unset REAL_AGENT_SECRET
unset REAL_AGENT_SUCCEED OPENCODE_BIN OPENCODE_AUTH_FILE REAL_AGENT_LOG REAL_SEEN_FILE
export PATH="$_export_path_save"

# 18. v1s7 fix round: guarded restore (MUST2), exempt-aware restore
# (MUST1), stderr-only provider match (SHOULD4).
# 18a. stashed .env -> restore BLOCKED (secret-path), no commit, stash kept,
# fallback never dispatched.
svc_a_reset
bash "$Q" enqueue --repo svc-a --ticket e4sec-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "secret restore work" >/dev/null
PUMP_STUB_PROVIDER_FAIL_LANES=build PUMP_STUB_PROVIDER_DIRTY=1 PUMP_STUB_PROVIDER_SECRET=1 expect_pass "pump-sec-blocked" bash "$PUMP" --root "$TMP" --max 1
if [ "$(row_status svc-a e4sec-1)" = "blocked" ] && grep -qF "restored_stash=blocked:secret-path" "$TMP/state/runs/svc-a__e4sec-1/provider-fallback.txt" 2>/dev/null && grep -qF "restore blocked (secret-path)" "$TMP/state/queue/svc-a__e4sec-1.blocked" 2>/dev/null && [ "$(lane_count e4sec-1 build-fallback)" = "0" ] && ! git -C "$TMP/svc-a" ls-tree -r --name-only "opencode/e4sec-1" 2>/dev/null | grep -qxF ".env" && git -C "$TMP/svc-a" stash list 2>/dev/null | grep -qF "provider-fallback"; then echo "ok: pump-sec-env-restore-blocked"; PASS=$((PASS+1)); else echo "NOT OK: e4sec-1 wrong status=[$(row_status svc-a e4sec-1)] branch=[$(git -C "$TMP/svc-a" branch --show-current 2>/dev/null)] fb=[$(lane_count e4sec-1 build-fallback)] ev=[$(cat "$TMP/state/runs/svc-a__e4sec-1/provider-fallback.txt" 2>/dev/null)] blocked=[$(cat "$TMP/state/queue/svc-a__e4sec-1.blocked" 2>/dev/null)] tree=[$(git -C "$TMP/svc-a" ls-tree -r --name-only opencode/e4sec-1 2>/dev/null | tr '\n' ' ')]"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
# 18b. stashed node_modules -> restore BLOCKED (junk-path) likewise.
svc_a_reset; rm -rf "$TMP/svc-a/node_modules" "$TMP/svc-a/.env" 2>/dev/null || true
bash "$Q" enqueue --repo svc-a --ticket e4junk-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "junk restore work" >/dev/null
PUMP_STUB_PROVIDER_FAIL_LANES=build PUMP_STUB_PROVIDER_DIRTY=1 PUMP_STUB_PROVIDER_JUNK=1 expect_pass "pump-junk-blocked" bash "$PUMP" --root "$TMP" --max 1
if [ "$(row_status svc-a e4junk-1)" = "blocked" ] && grep -qF "restored_stash=blocked:junk-path" "$TMP/state/runs/svc-a__e4junk-1/provider-fallback.txt" 2>/dev/null && [ "$(lane_count e4junk-1 build-fallback)" = "0" ] && ! git -C "$TMP/svc-a" ls-tree -r --name-only "opencode/e4junk-1" 2>/dev/null | grep -qF "node_modules" && git -C "$TMP/svc-a" stash list 2>/dev/null | grep -qF "provider-fallback"; then echo "ok: pump-junk-restore-blocked"; PASS=$((PASS+1)); else echo "NOT OK: e4junk-1 wrong status=[$(row_status svc-a e4junk-1)] fb=[$(lane_count e4junk-1 build-fallback)] ev=[$(cat "$TMP/state/runs/svc-a__e4junk-1/provider-fallback.txt" 2>/dev/null)] blocked=[$(cat "$TMP/state/queue/svc-a__e4junk-1.blocked" 2>/dev/null)]"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
rm -rf "$TMP/svc-a/node_modules" 2>/dev/null || true; svc_a_reset
# 18c. SHOULD4: provider phrase on STDOUT only + rc!=0 (no verify
# evidence) -> NO fallback (stderr-only matching).
bash "$Q" enqueue --repo svc-a --ticket e4so-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "stdout phrase work" >/dev/null
PUMP_STUB_STDOUT_PHRASE_TICKET=e4so-1 expect_pass "pump-stdout-phrase-no-fallback" bash "$PUMP" --root "$TMP" --max 1
if [ "$(row_status svc-a e4so-1)" = "blocked" ] && [ "$(lane_count e4so-1 build-fallback)" = "0" ] && [ ! -f "$TMP/state/runs/svc-a__e4so-1/provider-fallback.txt" ]; then echo "ok: pump-stdout-phrase-no-fallback"; PASS=$((PASS+1)); else echo "NOT OK: e4so-1 wrong status=[$(row_status svc-a e4so-1)] fb=[$(lane_count e4so-1 build-fallback)]"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
# 18d. MUST1 platform-shaped: ATTENTION.md dirty (exempt) + stashed
# partial from provider-failed run -> restore succeeds exempt-aware,
# partial restored+committed, ATTENTION modification preserved.
PLAT="$TMP/platroot"; mkdir -p "$PLAT/scripts" "$PLAT/opencode/models"
cp -a "$TMP/scripts/." "$PLAT/scripts/"
cp "$TMP/routing.json" "$PLAT/routing.json"
cp "$TMP/opencode/models/build.json" "$TMP/opencode/models/build-fallback.json" "$TMP/opencode/models/review.json" "$PLAT/opencode/models/"
printf '# platform fixture\n' >"$PLAT/scripts/workspace.conf"
git init -q -b main "$PLAT" 2>/dev/null || git init -q "$PLAT"
git -C "$PLAT" config user.email "test@example.com"; git -C "$PLAT" config user.name "test"; git -C "$PLAT" config commit.gpgsign false
printf 'live\n' >"$PLAT/ATTENTION.md"; printf 'live\n' >"$PLAT/RISK-LOG.md"; printf 'x\n' >"$PLAT/file.txt"
printf '/state/\n/scripts/\n/opencode/\n' >"$PLAT/.gitignore"
git -C "$PLAT" add -A; git -C "$PLAT" commit -qm "init platform"
printf 'operator-note-keep-me\n' >>"$PLAT/ATTENTION.md"
REPO_QUEUE_STATE="$PLAT/state" bash "$PLAT/scripts/repo-queue.sh" enqueue --repo platform --ticket plat-1 --lane build --task-class build --dir "$PLAT" --brief "platform provider work" >/dev/null
plat_rc=0
DISPATCH_GUARD_ROOT="$PLAT" PUMP_STUB_PROVIDER_FAIL_LANES=build PUMP_STUB_PROVIDER_DIRTY=1 bash "$PLAT/scripts/queue-pump.sh" --root "$PLAT" --state "$PLAT/state" --max 1 >"$TMP/plat-pump.out" 2>"$TMP/plat-pump.err" || plat_rc=$?
_plat_status="$(REPO_QUEUE_STATE="$PLAT/state" bash "$PLAT/scripts/repo-queue.sh" list 2>/dev/null | awk -F'\t' '$2=="plat-1"{print $5}')"
_plat_restore_commit="$(git -C "$PLAT" log -1 --format=%H --grep='restore provider-fallback' "refs/heads/opencode/plat-1" 2>/dev/null || true)"
if [ "$plat_rc" = "0" ] && [ "$_plat_status" = "done" ] && grep -qE '^restored_stash=[0-9a-f]{40}$' "$PLAT/state/runs/platform__plat-1/provider-fallback.txt" 2>/dev/null && git -C "$PLAT" show "opencode/plat-1:partial.txt" 2>/dev/null | grep -qF "partial work" && grep -qF "operator-note-keep-me" "$PLAT/ATTENTION.md" && [ -n "$_plat_restore_commit" ] && ! git -C "$PLAT" show --name-only --format= "$_plat_restore_commit" 2>/dev/null | grep -qxF "ATTENTION.md"; then echo "ok: pump-platform-exempt-restore"; PASS=$((PASS+1)); else echo "NOT OK: plat-1 wrong rc=$plat_rc status=[$_plat_status] ev=[$(cat "$PLAT/state/runs/platform__plat-1/provider-fallback.txt" 2>/dev/null)] attention=[$(tail -2 "$PLAT/ATTENTION.md" 2>/dev/null | tr '\n' ' ')] blocked=[$(cat "$PLAT/state/queue/platform__plat-1.blocked" 2>/dev/null)]"; tail -25 "$TMP/plat-pump.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi

# 19a. MUST1 status-failure containment: git-status shim armed by the
# stub spawn; f.txt uncommitted work + partial must survive untouched,
# no checkout change by the restore, stash preserved, blocked:status-failed.
svc_a_reset
printf 'base-f\n' >"$TMP/svc-a/f.txt"; git -C "$TMP/svc-a" add f.txt; git -C "$TMP/svc-a" commit -qm "fixture f" >/dev/null 2>&1 || true
printf 'stash-seed\n' >"$TMP/svc-a/f.txt"; git -C "$TMP/svc-a" stash push -q -m keepstash -- f.txt 2>/dev/null || true
REAL_GIT_BIN="$(command -v git)"
mkdir -p "$TMP/fakebin-status19"
cat >"$TMP/fakebin-status19/git" <<FAKEGIT19
#!/usr/bin/env bash
case "\$*" in
  *"status --porcelain"*)
    if [ -n "\${STATUS_FAIL_FLAG:-}" ] && [ -f "\$STATUS_FAIL_FLAG" ]; then
      echo "fake-git: status broken" >&2; exit 128
    fi
    ;;
esac
exec "$REAL_GIT_BIN" "\$@"
FAKEGIT19
chmod +x "$TMP/fakebin-status19/git"
export STATUS_FAIL_FLAG="$TMP/status-fail.flag"; export PUMP_STUB_TOUCH_FLAG="$STATUS_FAIL_FLAG"; rm -f "$STATUS_FAIL_FLAG"
bash "$Q" enqueue --repo svc-a --ticket e4status-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "status fail work" >/dev/null
PATH="$TMP/fakebin-status19:$PATH" PUMP_STUB_PROVIDER_FAIL_LANES=build PUMP_STUB_PROVIDER_DIRTY=1 PUMP_STUB_PROVIDER_FTX=1 expect_pass "pump-status-failed" bash "$PUMP" --root "$TMP" --max 1
_c1=0; [ "$(row_status svc-a e4status-1)" = "blocked" ] || _c1=1
_c2=0; grep -qF "restored_stash=blocked:status-failed" "$TMP/state/runs/svc-a__e4status-1/provider-fallback.txt" 2>/dev/null || _c2=1
_c3=0; grep -qF "restore blocked (status-failed)" "$TMP/state/queue/svc-a__e4status-1.blocked" 2>/dev/null || _c3=1
_c4=0; [ "$(lane_count e4status-1 build-fallback)" = "0" ] || _c4=1
_c5=0; grep -qF "precious-uncommitted" "$TMP/svc-a/f.txt" 2>/dev/null || _c5=1
_c6=0; [ -f "$TMP/svc-a/partial.txt" ] || _c6=1
_c7=0; [ "$(git -C "$TMP/svc-a" branch --show-current 2>/dev/null)" = "opencode/e4status-1" ] || _c7=1
_c8=0; git -C "$TMP/svc-a" stash list 2>/dev/null | grep -qF "keepstash" || _c8=1
if [ "$_c1" = "0" ] && [ "$_c2" = "0" ] && [ "$_c3" = "0" ] && [ "$_c4" = "0" ] && [ "$_c5" = "0" ] && [ "$_c6" = "0" ] && [ "$_c7" = "0" ] && [ "$_c8" = "0" ]; then echo "ok: pump-status-failed-contained"; PASS=$((PASS+1)); else echo "NOT OK: e4status-1 conjuncts c1=$_c1 c2=$_c2 c3=$_c3 c4=$_c4 c5=$_c5 c6=$_c6 c7=$_c7 c8=$_c8 status=[$(row_status svc-a e4status-1)] branch=[$(git -C "$TMP/svc-a" branch --show-current 2>/dev/null)] f=[$(cat "$TMP/svc-a/f.txt" 2>/dev/null)] partial=$([ -f "$TMP/svc-a/partial.txt" ] && echo yes || echo no) fb=[$(lane_count e4status-1 build-fallback)] ev=[$(cat "$TMP/state/runs/svc-a__e4status-1/provider-fallback.txt" 2>/dev/null)] blocked=[$(cat "$TMP/state/queue/svc-a__e4status-1.blocked" 2>/dev/null)] stash=[$(git -C "$TMP/svc-a" stash list 2>/dev/null)]"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
rm -f "$STATUS_FAIL_FLAG"; unset STATUS_FAIL_FLAG PUMP_STUB_TOUCH_FLAG
svc_a_reset; rm -f "$TMP/svc-a/f.txt" 2>/dev/null || true; git -C "$TMP/svc-a" checkout -q -- . 2>/dev/null || true; svc_a_reset

# Size guard (seam-splits S5): entry + every pump lib ≤600 lines.
for _szf in queue-pump.sh pump-queue.sh pump-prepare.sh pump-finalize.sh; do
  _sz="$(wc -l <"$HERE/$_szf" | tr -d ' ')"
  if [ "$_sz" -le 600 ]; then echo "ok: size-${_szf}-le600 ($_sz)"; PASS=$((PASS+1)); else echo "NOT OK: size-${_szf}-le600 ($_sz > 600)"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
done

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
