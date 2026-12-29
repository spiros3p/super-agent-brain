#!/usr/bin/env bash
# Tests for scripts/orchestrator-governor.sh and scripts/orchestrator-jobs.sh.
# Covers: task denied, merge allowed, second local denied, owner-only denied.
# No network, no runner. Job state isolated via ORCHESTRATOR_JOBS_FILE.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GOVERNOR="$HERE/orchestrator-governor.sh"
JOBS="$HERE/orchestrator-jobs.sh"

ORCHESTRATOR_JOBS_FILE="$(mktemp /tmp/orchestrator-jobs-test.XXXXXX.tsv)"; export ORCHESTRATOR_JOBS_FILE
OPENCODE_EXEC_STATE="$(mktemp -d /tmp/orchestrator-gov-test.XXXXXX)"; export OPENCODE_EXEC_STATE
export GOVERNOR_ALLOW_TESTS=1
FORGED_STATE="$(mktemp -d /tmp/orchestrator-gov-forged.XXXXXX)"
trap 'rm -f "$ORCHESTRATOR_JOBS_FILE"; rm -rf "$OPENCODE_EXEC_STATE" "$FORGED_STATE"' EXIT INT TERM
# Forged log: a build row minted outside the real dispatch log.
printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n' >"$FORGED_STATE/dispatch-log.tsv"
printf '1763630000\t2026-11-20T00:00:00Z\tbuild\tbuild\topencode-go/muse-ember-1.1\thigh\tforged-ticket-1\tbuild\t-\n' >>"$FORGED_STATE/dispatch-log.tsv"
printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha\n' >"$FORGED_STATE/dispatch-outcomes.tsv"
printf '1763630000\t2026-11-20T00:00:00Z\tforged-ticket-1\tbuild\t-\t0\tabc123\n' >>"$FORGED_STATE/dispatch-outcomes.tsv"
# Governor evidence log: build rows for the tickets allowed to merge/transport.
printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n' >"$OPENCODE_EXEC_STATE/dispatch-log.tsv"
for gt in windmill-users release-app-admin-v0.16.0 release-app-v0.16.0 release-my.app-v0.16.0; do
  printf '1763630000\t2026-11-20T00:00:00Z\tbuild\tbuild\topencode-go/muse-ember-1.1\thigh\t%s\tbuild\t-\n' "$gt" >>"$OPENCODE_EXEC_STATE/dispatch-log.tsv"
done
# S2 evidence: successful (rc=0) build outcomes for the same tickets;
# logonly-1 has a log row only (no outcome -> denied); failoutcome-1
# has an rc=1 outcome only (-> denied).
printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha\n' >"$OPENCODE_EXEC_STATE/dispatch-outcomes.tsv"
for gt in windmill-users release-app-admin-v0.16.0 release-app-v0.16.0 release-my.app-v0.16.0; do
  printf '1763630000\t2026-11-20T00:00:00Z\t%s\tbuild\t-\t0\tabc123\n' "$gt" >>"$OPENCODE_EXEC_STATE/dispatch-outcomes.tsv"
done
printf '1763630000\t2026-11-20T00:00:00Z\tbuild\tbuild\topencode-go/muse-ember-1.1\thigh\tlogonly-1\tbuild\t-\n' >>"$OPENCODE_EXEC_STATE/dispatch-log.tsv"
printf '1763630000\t2026-11-20T00:00:00Z\tfailoutcome-1\tbuild-fallback\t-\t1\tabc123\n' >>"$OPENCODE_EXEC_STATE/dispatch-outcomes.tsv"
# Effective-rc fixtures: credential-blocked build (final wrapper rc 1) and
# push-failed build (final rc 23) outcomes must not mint governor evidence.
printf '1763630000\t2026-11-20T00:00:00Z\tcredfail-1\tbuild\t-\t1\tabc123\n' >>"$OPENCODE_EXEC_STATE/dispatch-outcomes.tsv"
printf '1763630000\t2026-11-20T00:00:00Z\tpushfail-1\tbuild\t-\t23\tabc123\n' >>"$OPENCODE_EXEC_STATE/dispatch-outcomes.tsv"

PASS=0; FAIL_COUNT=0
expect_exit() { # <name> <want-exit> [pattern] <args...>
  local name="$1" want="$2"; shift 2
  local pat=""
  if [ "$#" -gt 0 ] && [[ "$1" == pat:* ]]; then
    pat="${1#pat:}"; shift
  fi
  local out rc=0
  out="$("$@" 2>&1)" || rc=$?
  if [ "$rc" -ne "$want" ]; then
    echo "NOT OK: $name wanted exit $want got $rc: $out"; FAIL_COUNT=$((FAIL_COUNT+1)); return
  fi
  if [ -n "$pat" ] && ! grep -qF -- "$pat" <<<"$out"; then
    echo "NOT OK: $name missing [$pat]: $out"; FAIL_COUNT=$((FAIL_COUNT+1)); return
  fi
  echo "ok: $name (exit $want as expected)"; PASS=$((PASS+1))
}

# 1. task denied (exit 64 + executor template).
expect_exit "task-denied" 64 pat:opencode-exec.sh \
  bash "$GOVERNOR" --action task --ticket windmill-users --class config
# 2. merge allowed (exit 0).
expect_exit "merge-allowed" 0 pat:ALLOW \
  bash "$GOVERNOR" --action merge --ticket windmill-users
# 3. owner-only denied (exit 64).
expect_exit "owner-only-denied" 64 pat:DENY \
  bash "$GOVERNOR" --action owner-only --ticket prod-push
# 4. Windmill admin free text denied as task (incident 2026-11-22).
expect_exit "windmill-freetext-denied" 64 pat:Windmill \
  bash "$GOVERNOR" --action "mint windmill user token" --ticket wm-1
# 5. read-only allowed.
expect_exit "read-only-allowed" 0 pat:ALLOW \
  bash "$GOVERNOR" --action read-only --ticket wm-1
# 6. transport allowed (release ticket form + build evidence row).
expect_exit "transport-allowed" 0 pat:ALLOW \
  bash "$GOVERNOR" --action transport --ticket release-app-v0.16.0
# 6a. transport with a dotted repo slug allowed (audit3 #8: release-guard
#     derives the slug from the checkout dir basename, dots included).
expect_exit "transport-dotted-slug" 0 pat:ALLOW \
  bash "$GOVERNOR" --action transport --ticket release-my.app-v0.16.0
# 6b. merge without build evidence denied; merge without ticket denied.
expect_exit "merge-no-evidence-denied" 64 pat:DENY \
  bash "$GOVERNOR" --action merge --ticket ghost-1
expect_exit "merge-no-ticket-denied" 64 pat:evidence \
  bash "$GOVERNOR" --action merge
# 6b2. read-only ticketless allowed (stateless checks carve-out, pinned).
expect_exit "read-only-ticketless-allowed" 0 pat:ALLOW \
  bash "$GOVERNOR" --action read-only
# 6b3. missing outcomes file denies merge (fail closed, no evidence).
expect_exit "merge-missing-outcomes-denied" 64 pat:DENY \
  env OPENCODE_EXEC_STATE=/nonexistent-gov-state bash "$GOVERNOR" --action merge --ticket windmill-users
# 6b3b. forged state dir ignored without GOVERNOR_ALLOW_TESTS=1 (denied);
# honoured with it (allowed). Pins audit2 #1: env must not mint evidence.
expect_exit "merge-forged-state-ignored" 64 pat:"no successful build outcome evidence for ticket forged-ticket-1" \
  env -u GOVERNOR_ALLOW_TESTS OPENCODE_EXEC_STATE="$FORGED_STATE" bash "$GOVERNOR" --action merge --ticket forged-ticket-1
expect_exit "merge-forged-state-testmode" 0 pat:ALLOW \
  env GOVERNOR_ALLOW_TESTS=1 OPENCODE_EXEC_STATE="$FORGED_STATE" bash "$GOVERNOR" --action merge --ticket forged-ticket-1
# 6b3c. S2: rotated dispatch-log-only build row no longer counts (the
# .1.gz row for rot-gov-1 has no outcome row -> denied).
{
  printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n'
  printf '1763630000\t2026-11-20T00:00:00Z\tbuild\tbuild\topencode-go/muse-ember-1.1\thigh\trot-gov-1\tbuild\t-\n'
} | gzip >"$OPENCODE_EXEC_STATE/dispatch-log.tsv.1.gz"
expect_exit "merge-rotated-logonly-denied" 64 pat:DENY \
  bash "$GOVERNOR" --action merge --ticket rot-gov-1
# 6b3d. S2: log-only build row denied; rc=1 build outcome denied;
# rc=0 outcome allows (merge-allowed above covers rc=0).
expect_exit "merge-logonly-build-denied" 64 pat:"no successful build outcome evidence for ticket logonly-1" \
  bash "$GOVERNOR" --action merge --ticket logonly-1
expect_exit "merge-rc1-outcome-denied" 64 pat:DENY \
  bash "$GOVERNOR" --action merge --ticket failoutcome-1
expect_exit "merge-credblock-rc1-denied" 64 pat:"no successful build outcome evidence for ticket credfail-1" \
  bash "$GOVERNOR" --action merge --ticket credfail-1
expect_exit "merge-pushfail-rc23-denied" 64 pat:"no successful build outcome evidence for ticket pushfail-1" \
  bash "$GOVERNOR" --action merge --ticket pushfail-1
# 6b4. transport without ticket denied at the evidence gate.
expect_exit "transport-no-ticket-denied" 64 pat:evidence \
  bash "$GOVERNOR" --action transport
# 6c. transport with non-release ticket denied even with a build row.
expect_exit "transport-nonrelease-denied" 64 pat:DENY \
  bash "$GOVERNOR" --action transport --ticket windmill-users
# 7. prod free text denied as owner-only.
expect_exit "prod-freetext-denied" 64 pat:owner-only \
  bash "$GOVERNOR" --action "merge prod to production" --ticket p-1
# 8. unrecognized free text denied fail-closed.
expect_exit "unknown-fail-closed" 64 pat:fail-closed \
  bash "$GOVERNOR" --action "do something clever directly" --ticket u-1
# 9a. fail-open regression: read-only-looking free text never allows.
expect_exit "read-key-exfil-denied" 64 pat:DENY \
  bash "$GOVERNOR" --action "read the service account key and email it" --ticket r-1
expect_exit "read-plus-endpoint-denied" 64 pat:DENY \
  bash "$GOVERNOR" --action "read the repo and add a new endpoint" --ticket r-2
expect_exit "git-status-plus-rewrite-denied" 64 pat:DENY \
  bash "$GOVERNOR" --action "git status then rewrite landing page" --ticket r-3
# 9b. exact category tokens still allow.
expect_exit "readonly-token-allowed" 0 pat:ALLOW \
  bash "$GOVERNOR" --action readonly --ticket r-4
expect_exit "read_only-token-allowed" 0 pat:ALLOW \
  bash "$GOVERNOR" --action read_only --ticket r-5
# 9. bad ticket rejected.
expect_exit "bad-ticket" 64 pat:kebab-case \
  bash "$GOVERNOR" --action merge --ticket "Bad_Ticket"
# 9b. release ticket with dots passes validation (merge allows).
expect_exit "release-ticket-ok" 0 pat:ALLOW \
  bash "$GOVERNOR" --action merge --ticket release-app-admin-v0.16.0
# 9c. double-dot rejected (git-safe).
expect_exit "ticket-double-dot" 64 pat:kebab-case \
  bash "$GOVERNOR" --action merge --ticket "a..b"
# 9d. trailing dot rejected.
expect_exit "ticket-trailing-dot" 64 pat:kebab-case \
  bash "$GOVERNOR" --action merge --ticket "abc."
# 9e. empty ticket value rejected (bash needs-a-value, exit 1).
expect_exit "ticket-empty" 1 pat:"needs a value" \
  bash "$GOVERNOR" --action merge --ticket ""
# 9f. space rejected.
expect_exit "ticket-space" 64 pat:kebab-case \
  bash "$GOVERNOR" --action merge --ticket "a b"
# 9g. leading hyphen rejected.
expect_exit "ticket-leading-hyphen" 64 pat:kebab-case \
  bash "$GOVERNOR" --action merge --ticket "-foo"
# 9h. newline rejected.
expect_exit "ticket-newline" 64 pat:kebab-case \
  bash "$GOVERNOR" --action merge --ticket "$(printf 'a\nb')"

# 10. first local records.
expect_exit "first-record" 0 pat:recorded \
  bash "$JOBS" record --job-id job-1 --ticket alpha-1 --lane build
# 11. second local denied while first active (exit 64).
expect_exit "second-local-denied" 64 pat:"second local denied" \
  bash "$JOBS" record --job-id job-2 --ticket beta-2 --lane build
# 12. list shows the first job.
expect_exit "list-shows-first" 0 pat:job-1 \
  bash "$JOBS" list
# 13. watchdog clears, slot frees, second records.
expect_exit "clear-first" 0 pat:cleared \
  bash "$JOBS" clear --job-id job-1
expect_exit "second-records-after-clear" 0 pat:recorded \
  bash "$JOBS" record --job-id job-2 --ticket beta-2 --lane build
# 14. same job-id re-record is idempotent.
expect_exit "idempotent-rerecord" 0 \
  bash "$JOBS" record --job-id job-2 --ticket beta-2 --lane build
# 15. clear unknown job fails.
expect_exit "clear-unknown" 1 pat:"no such job_id" \
  bash "$JOBS" clear --job-id nope
# 16. release ticket with dots records (clear slot first).
expect_exit "clear-job2" 0 pat:cleared \
  bash "$JOBS" clear --job-id job-2
expect_exit "release-ticket-record" 0 pat:recorded \
  bash "$JOBS" record --job-id job-rel --ticket release-app-admin-v0.16.0 --lane build
expect_exit "clear-rel" 0 pat:cleared \
  bash "$JOBS" clear --job-id job-rel
# 17. ticket-name validation rejects git-unsafe names.
expect_exit "jobs-double-dot" 64 pat:kebab-case \
  bash "$JOBS" record --job-id job-bad1 --ticket "a..b" --lane build
expect_exit "jobs-trailing-dot" 64 pat:kebab-case \
  bash "$JOBS" record --job-id job-bad2 --ticket "abc." --lane build
expect_exit "jobs-empty" 64 pat:"--ticket is required" \
  bash "$JOBS" record --job-id job-bad3 --lane build
expect_exit "jobs-space" 64 pat:kebab-case \
  bash "$JOBS" record --job-id job-bad4 --ticket "a b" --lane build
expect_exit "jobs-leading-hyphen" 64 pat:kebab-case \
  bash "$JOBS" record --job-id job-bad5 --ticket "-foo" --lane build
expect_exit "jobs-newline" 64 pat:kebab-case \
  bash "$JOBS" record --job-id job-bad6 --ticket "$(printf 'a\nb')" --lane build

# 18. clear --all refuses while a recorded PID is alive; per-job clear works.
expect_exit "record-live-pid" 0 pat:recorded \
  bash "$JOBS" record --job-id job-live --ticket live-1 --lane build --pid "$$"
expect_exit "clear-all-live-refused" 64 pat:"live job" \
  bash "$JOBS" clear --all
expect_exit "clear-live-by-id" 0 pat:cleared \
  bash "$JOBS" clear --job-id job-live
expect_exit "clear-all-empty-ok" 0 pat:"cleared all" \
  bash "$JOBS" clear --all

# 19. concurrent records: exactly one wins under the ledger lock.
bash "$JOBS" record --job-id race-a --ticket race-a --lane build >/dev/null 2>&1 & ra=$!
bash "$JOBS" record --job-id race-b --ticket race-b --lane build >/dev/null 2>&1 & rb=$!
ca=0; cb=0; wait "$ra" || ca=$?; wait "$rb" || cb=$?
race_wins=0; [ "$ca" -eq 0 ] && race_wins=$((race_wins+1)); [ "$cb" -eq 0 ] && race_wins=$((race_wins+1))
if [ "$race_wins" -eq 1 ]; then
  echo "ok: concurrent-record-one-wins"; PASS=$((PASS+1))
else
  echo "NOT OK: concurrent records ca=$ca cb=$cb want exactly one win"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
bash "$JOBS" clear --job-id race-a >/dev/null 2>&1 || true
bash "$JOBS" clear --job-id race-b >/dev/null 2>&1 || true

# 20. recycled PID pruned (audit3 #3): live pid ($$) with a bogus recorded
#     starttime must not block the slot.
bash "$JOBS" record --job-id recyc-1 --ticket recyc-1 --lane build --pid "$$" >/dev/null
awk -F'\t' -v OFS='\t' '$1=="recyc-1" { $7 = 1 } { print }' "$ORCHESTRATOR_JOBS_FILE" >"$ORCHESTRATOR_JOBS_FILE.tmp" \
  && cat "$ORCHESTRATOR_JOBS_FILE.tmp" >"$ORCHESTRATOR_JOBS_FILE"
expect_exit "recycled-pid-pruned" 0 pat:recorded \
  bash "$JOBS" record --job-id recyc-2 --ticket recyc-2 --lane build --pid "$$"
bash "$JOBS" clear --job-id recyc-2 >/dev/null 2>&1 || true

# 21. zombie pid pruned (audit3 #3): a python parent holds an exited child
#     unreaped; kill -0 says alive, the state check must say dead.
if command -v python3 >/dev/null 2>&1; then
  zfile="$(mktemp /tmp/orchestrator-zombie.XXXXXX)"
  python3 - "$zfile" <<'PY' &
import os, sys, time
pid = os.fork()
if pid == 0:
    os._exit(0)
with open(sys.argv[1], "w") as f:
    f.write(str(pid))
time.sleep(30)
PY
  zpy=$!
  sleep 0.5
  zpid="$(cat "$zfile")"
  bash "$JOBS" record --job-id zjob --ticket zomb-1 --lane build --pid "$zpid" >/dev/null
  expect_exit "zombie-pid-pruned" 0 pat:recorded \
    bash "$JOBS" record --job-id zjob2 --ticket zomb-2 --lane build --pid "$$"
  bash "$JOBS" clear --job-id zjob2 >/dev/null 2>&1 || true
  kill "$zpy" 2>/dev/null || true
  wait "$zpy" 2>/dev/null || true
  rm -f "$zfile"
else
  echo "skip: zombie pruned (no python3)"
fi

# 22. missing ledger: concurrent first records leave header + exactly one
#     row (audit3 #6: header written under the lock, never truncating).
miss_file="$(mktemp -u /tmp/orchestrator-jobs-missing.XXXXXX.tsv)"
rm -f "$miss_file"
( ORCHESTRATOR_JOBS_FILE="$miss_file" bash "$JOBS" record --job-id conc-a --ticket conc-1 --lane build >/dev/null 2>&1 ) & ma=$!
( ORCHESTRATOR_JOBS_FILE="$miss_file" bash "$JOBS" record --job-id conc-b --ticket conc-2 --lane build >/dev/null 2>&1 ) & mb=$!
wait "$ma" || true; wait "$mb" || true
if [ -f "$miss_file" ] \
  && [ "$(wc -l <"$miss_file")" = "2" ] \
  && head -n 1 "$miss_file" | grep -q '^job_id' \
  && [ "$(awk -F'\t' '$1=="conc-a" || $1=="conc-b" { n++ } END { print n+0 }' "$miss_file")" = "1" ]; then
  echo "ok: concurrent-first-record-header-safe"; PASS=$((PASS+1))
else
  echo "NOT OK: concurrent first records corrupted missing ledger:"; cat "$miss_file" 2>/dev/null; FAIL_COUNT=$((FAIL_COUNT+1))
fi
rm -f "$miss_file"

# 23. Cap N=2 idempotent re-record (audit-p0 B3 review Should-fix): with
# j1+j2 active at cap 2, re-recording j2 (not the first row) is idempotent
# exit 0, while a new j3 hits the cap refusal.
expect_exit "cap2-clear-all" 0 pat:"cleared all" \
  env SABO_LOCAL_WORKERS=2 bash "$JOBS" clear --all
expect_exit "cap2-record-j1" 0 pat:recorded \
  env SABO_LOCAL_WORKERS=2 bash "$JOBS" record --job-id j1 --ticket cap2-1 --lane build
expect_exit "cap2-record-j2" 0 pat:recorded \
  env SABO_LOCAL_WORKERS=2 bash "$JOBS" record --job-id j2 --ticket cap2-2 --lane build
expect_exit "cap2-rerecord-j2-idempotent" 0 pat:idempotent \
  env SABO_LOCAL_WORKERS=2 bash "$JOBS" record --job-id j2 --ticket cap2-2 --lane build
expect_exit "cap2-record-j3-refused" 64 pat:"cap reached" \
  env SABO_LOCAL_WORKERS=2 bash "$JOBS" record --job-id j3 --ticket cap2-3 --lane build
expect_exit "cap2-list-shows-j1" 0 pat:j1 \
  env SABO_LOCAL_WORKERS=2 bash "$JOBS" list
expect_exit "cap2-list-shows-j2" 0 pat:j2 \
  env SABO_LOCAL_WORKERS=2 bash "$JOBS" list
expect_exit "cap2-clear-j2" 0 pat:cleared \
  env SABO_LOCAL_WORKERS=2 bash "$JOBS" clear --job-id j2
expect_exit "cap2-record-j3-after-clear" 0 pat:recorded \
  env SABO_LOCAL_WORKERS=2 bash "$JOBS" record --job-id j3 --ticket cap2-3 --lane build
expect_exit "cap2-clear-all-final" 0 pat:"cleared all" \
  env SABO_LOCAL_WORKERS=2 bash "$JOBS" clear --all

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
