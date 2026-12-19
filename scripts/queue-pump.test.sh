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
cp "$HERE/dispatch-guard.sh" "$TMP/scripts/dispatch-guard.sh"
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
case "${1:-}" in
  ensure-local|stop-local) exit 0 ;;
  *) echo "executor-mode stub: unknown command ${1:-}" >&2; exit 1 ;;
esac
EOF
# Stub opencode-exec: log argv, succeed (no real executor runs).
cat >"$TMP/scripts/opencode-exec.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${PUMP_EXEC_LOG:?missing PUMP_EXEC_LOG}"
exit 0
EOF
# Logging jobs-ledger wrapper: record argv, delegate to the real ledger.
cat >"$TMP/scripts/orchestrator-jobs.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${PUMP_JOBS_LOG:?missing PUMP_JOBS_LOG}"
exec bash "$(dirname "${BASH_SOURCE[0]}")/orchestrator-jobs.real.sh" "$@"
EOF
chmod +x "$TMP/scripts/"*.sh

Q="$TMP/scripts/repo-queue.sh"
PUMP="$TMP/scripts/queue-pump.sh"
export REPO_QUEUE_STATE="$TMP/state"
export DISPATCH_GUARD_ROOT="$TMP"
export PUMP_EXEC_LOG="$TMP/exec.log"
export PUMP_JOBS_LOG="$TMP/jobs.log"
: >"$PUMP_EXEC_LOG"; : >"$PUMP_JOBS_LOG"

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

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
