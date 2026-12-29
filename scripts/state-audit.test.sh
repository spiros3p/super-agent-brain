#!/usr/bin/env bash
# Offline tests for scripts/state-audit.sh: fixture state dirs in tmp only
# (per-check findings, absent-dir pass, real-root no-crash). Zero network.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AUDIT="$HERE/state-audit.sh"
REPO_ROOT="$(dirname "$HERE")"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
check() { # <name> <got> <want>
  if [ "$2" = "$3" ]; then pass=$((pass+1)); printf 'ok   %s\n' "$1";
  else fail=$((fail+1)); printf 'FAIL %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3"; fi
}
has() { # <name> <haystack-file> <needle>
  if grep -qF -- "$3" "$2"; then pass=$((pass+1)); printf 'ok   %s\n' "$1";
  else fail=$((fail+1)); printf 'FAIL %s (missing: %s)\n' "$1" "$3"; fi
}
hasnt() { # <name> <haystack-file> <needle>
  if grep -qF -- "$3" "$2"; then fail=$((fail+1)); printf 'FAIL %s (unexpected: %s)\n' "$1" "$3";
  else pass=$((pass+1)); printf 'ok   %s\n' "$1"; fi
}

NOW="$(date +%s)"
RECENT=$((NOW - 3600))
OLD8=$((NOW - 8 * 86400))
OLD9=$((NOW - 9 * 86400))
OLD30=$((NOW - 30 * 86400))

DLOG_HEADER="$(printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\trepo\tdir\trisk')"
Q_HEADER="$(printf 'repo\tticket\tlane\ttask-class\tstatus\tenqueued_epoch\tupdated_epoch\tpid\tpump_starttime')"

make_root() { # <dir>: fixture root with lane files
  mkdir -p "$1/opencode/models"
  local lane
  for lane in build review smoke architect; do
    printf '{}\n' >"$1/opencode/models/$lane.json"
  done
}

make_state() { # <dir>: state dir with queue/ subdir
  mkdir -p "$1/queue"
}

qrow() { # <queue-file> <repo> <ticket> <status> <enqueued> [pid] [pump_starttime]
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$2" "$3" build build "$4" "$5" "$5" "${6:--}" "${7:--}" >>"$1"
}

payload() { # <state> <prefix>: write brief+args pair
  printf 'brief text\n' >"$1/queue/$2.brief"
  printf -- '--lane\nbuild\n' >"$1/queue/$2.args"
}

run_audit() { # <root> <state> [extra args...]; sets rc, writes $TMP/out $TMP/err
  local root="$1" state="$2"; shift 2
  rc=0
  bash "$AUDIT" --root "$root" --state-dir "$state" "$@" >"$TMP/out" 2>"$TMP/err" || rc=$?
}

# 1. Absent state dir = fresh workspace: clean pass with note.
FIX="$TMP/root1"; make_root "$FIX"
run_audit "$FIX" "$TMP/no-such-state"
check "absent-exit" "$rc" "0"
has "absent-note" "$TMP/out" "state dir absent: nothing to audit"

# 2. Present state dir with no ledger files: clean pass.
FIX="$TMP/root2"; make_root "$FIX"; make_state "$TMP/state2"
run_audit "$FIX" "$TMP/state2"
check "empty-exit" "$rc" "0"
has "empty-ok" "$TMP/out" "state-audit: OK (0 findings)"

# 3. Clean fixture: valid + legacy-col rows, live running sidecar, done row
#    without payload, matching/old singleton+repo locks: all pass.
FIX="$TMP/root3"; make_root "$FIX"; ST="$TMP/state3"; make_state "$ST"
{
  printf '%s\n' "$DLOG_HEADER"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$RECENT" "2026-01-01T00:00:00Z" build build m v t-ok build "" platform /ws LOW
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$RECENT" "2026-01-01T00:00:00Z" smoke plan m v t-legacy11 build "" platform /ws
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$RECENT" "2026-01-01T00:00:00Z" build build m v t-legacy9 build ""
} >"$ST/dispatch-log.tsv"
printf '%s\n' "$Q_HEADER" >"$ST/repo-queue.tsv"
qrow "$ST/repo-queue.tsv" alpha/beta t1 queued "$RECENT"
qrow "$ST/repo-queue.tsv" alpha/beta t2-run running "$RECENT" "$$" "$(awk '{print $22}' "/proc/$$/stat")"
qrow "$ST/repo-queue.tsv" alpha/beta t3-blocked blocked "$OLD8"
qrow "$ST/repo-queue.tsv" alpha/beta t4-done "done" "$OLD8"
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
  gamma t5-legacy8 build build queued "$RECENT" "$RECENT" - >>"$ST/repo-queue.tsv"
payload "$ST" "alpha__beta__t1"
payload "$ST" "alpha__beta__t2-run"
printf '%s\t%s\t%s\n' "$$" "$(awk '{print $22}' "/proc/$$/stat")" job1 >"$ST/queue/alpha__beta__t2-run.running"
payload "$ST" "alpha__beta__t3-blocked"
payload "$ST" "gamma__t5-legacy8"
: >"$ST/queue.lock"; touch -d "@$OLD30" "$ST/queue.lock" # generic non-repo lock: never orphan by age (legacy local.lock tolerated the same way)
: >"$ST/queue-pump.lock"; touch -d "@$OLD30" "$ST/queue-pump.lock"
: >"$ST/repo-alpha_beta.lock"; touch -d "@$OLD30" "$ST/repo-alpha_beta.lock"
run_audit "$FIX" "$ST"
check "clean-exit" "$rc" "0"
has "clean-ok" "$TMP/out" "state-audit: OK (0 findings)"

# 4. unknown-lane: dispatch row lane with no models file.
FIX="$TMP/root4"; make_root "$FIX"; ST="$TMP/state4"; make_state "$ST"
{
  printf '%s\n' "$DLOG_HEADER"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$RECENT" "2026-01-01T00:00:00Z" nope-lane build m v t-x build "" platform /ws LOW
} >"$ST/dispatch-log.tsv"
run_audit "$FIX" "$ST"
check "unknown-lane-exit" "$rc" "1"
has "unknown-lane-finding" "$TMP/out" "FINDING unknown-lane lane=nope-lane"
has "unknown-lane-ticket" "$TMP/out" "ticket=t-x"

# 5. malformed-row: dispatch-log row with far too few columns.
FIX="$TMP/root5"; make_root "$FIX"; ST="$TMP/state5"; make_state "$ST"
{
  printf '%s\n' "$DLOG_HEADER"
  printf '123\t2026-01-01T00:00:00Z\tbuild\n'
} >"$ST/dispatch-log.tsv"
run_audit "$FIX" "$ST"
check "malformed-dispatch-exit" "$rc" "1"
has "malformed-dispatch-finding" "$TMP/out" "FINDING malformed-row dispatch-log.tsv"
has "malformed-dispatch-cols" "$TMP/out" "cols=3"

# 6. malformed-row: repo-queue row with far too few columns.
FIX="$TMP/root6"; make_root "$FIX"; ST="$TMP/state6"; make_state "$ST"
{
  printf '%s\n' "$Q_HEADER"
  printf 'alpha/beta\tt1\tbuild\n'
} >"$ST/repo-queue.tsv"
run_audit "$FIX" "$ST"
check "malformed-queue-exit" "$rc" "1"
has "malformed-queue-finding" "$TMP/out" "FINDING malformed-row repo-queue.tsv"

# 7. stale-queue by age (queued, older than default 7d); env override passes.
FIX="$TMP/root7"; make_root "$FIX"; ST="$TMP/state7"; make_state "$ST"
printf '%s\n' "$Q_HEADER" >"$ST/repo-queue.tsv"
qrow "$ST/repo-queue.tsv" alpha/beta told queued "$OLD8"
payload "$ST" "alpha__beta__told"
run_audit "$FIX" "$ST"
check "stale-age-exit" "$rc" "1"
has "stale-age-finding" "$TMP/out" "FINDING stale-queue"
has "stale-age-ticket" "$TMP/out" "ticket=told"
has "stale-age-reason" "$TMP/out" "reason=age"
rc=0
STATE_AUDIT_STALE_DAYS=30 bash "$AUDIT" --root "$FIX" --state-dir "$ST" >"$TMP/out" 2>"$TMP/err" || rc=$?
check "stale-env-override-exit" "$rc" "0"

# 8. stale-queue by dead sidecar pid (running, recent enqueue).
FIX="$TMP/root8"; make_root "$FIX"; ST="$TMP/state8"; make_state "$ST"
printf '%s\n' "$Q_HEADER" >"$ST/repo-queue.tsv"
qrow "$ST/repo-queue.tsv" alpha/beta trun running "$RECENT" 999999 111
payload "$ST" "alpha__beta__trun"
printf '%s\t%s\t%s\n' 999999 111 job1 >"$ST/queue/alpha__beta__trun.running"
run_audit "$FIX" "$ST"
check "stale-running-exit" "$rc" "1"
has "stale-running-finding" "$TMP/out" "FINDING stale-queue"
has "stale-running-reason" "$TMP/out" "dead-sidecar-pid=999999"

# 9. unresolvable-row: live queue row missing its .brief payload.
FIX="$TMP/root9"; make_root "$FIX"; ST="$TMP/state9"; make_state "$ST"
printf '%s\n' "$Q_HEADER" >"$ST/repo-queue.tsv"
qrow "$ST/repo-queue.tsv" alpha/beta tmiss queued "$RECENT"
printf -- '--lane\nbuild\n' >"$ST/queue/alpha__beta__tmiss.args"
run_audit "$FIX" "$ST"
check "unresolvable-row-exit" "$rc" "1"
has "unresolvable-row-finding" "$TMP/out" "FINDING unresolvable-row"
has "unresolvable-row-missing" "$TMP/out" "ticket=tmiss"
has "unresolvable-row-brief" "$TMP/out" "missing=brief"

# 10. unresolvable-row: orphan artifacts with no queue row at all.
FIX="$TMP/root10"; make_root "$FIX"; ST="$TMP/state10"; make_state "$ST"
printf '%s\n' "$Q_HEADER" >"$ST/repo-queue.tsv"
payload "$ST" "ghost__t9"
run_audit "$FIX" "$ST"
check "orphan-artifact-exit" "$rc" "1"
has "orphan-artifact-brief" "$TMP/out" "artifact=ghost__t9.brief"
has "orphan-artifact-args" "$TMP/out" "artifact=ghost__t9.args"

# 11. orphan-lock: repo lock with no queue row passes fresh, fails stale.
FIX="$TMP/root11"; make_root "$FIX"; ST="$TMP/state11"; make_state "$ST"
printf '%s\n' "$Q_HEADER" >"$ST/repo-queue.tsv"
: >"$ST/repo-ghost.lock"
run_audit "$FIX" "$ST"
check "orphan-lock-fresh-exit" "$rc" "0"
touch -d "@$OLD30" "$ST/repo-ghost.lock"
run_audit "$FIX" "$ST"
check "orphan-lock-stale-exit" "$rc" "1"
has "orphan-lock-finding" "$TMP/out" "FINDING orphan-lock file=repo-ghost.lock"
has "orphan-lock-reason" "$TMP/out" "reason=no-queue-row"

# 12. orphan-lock: lock content recording a dead pid fails even when fresh.
FIX="$TMP/root12"; make_root "$FIX"; ST="$TMP/state12"; make_state "$ST"
printf '%s\t%s\n' 999999 111 >"$ST/custom.lock"
run_audit "$FIX" "$ST"
check "orphan-lock-deadpid-exit" "$rc" "1"
has "orphan-lock-deadpid-finding" "$TMP/out" "FINDING orphan-lock file=custom.lock"
has "orphan-lock-deadpid-reason" "$TMP/out" "reason=dead-pid"

# 13. Usage/io errors exit 2.
FIX="$TMP/root13"; make_root "$FIX"; ST="$TMP/state13"; make_state "$ST"
run_audit "$FIX" "$ST" --bogus
check "usage-unknown-exit" "$rc" "2"
rc=0
bash "$AUDIT" --root "$FIX" --state-dir >"$TMP/out" 2>"$TMP/err" || rc=$?
check "usage-missing-value-exit" "$rc" "2"
rc=0
bash "$AUDIT" --root "$FIX" --state-dir= >"$TMP/out" 2>"$TMP/err" || rc=$?
check "usage-empty-value-exit" "$rc" "2"
rc=0
bash "$AUDIT" --root= --state-dir "$ST" >"$TMP/out" 2>"$TMP/err" || rc=$?
check "usage-empty-root-eq-exit" "$rc" "2"
rc=0
bash "$AUDIT" --root "" --state-dir "$ST" >"$TMP/out" 2>"$TMP/err" || rc=$?
check "usage-empty-root-exit" "$rc" "2"
rc=0
STATE_AUDIT_STALE_DAYS=abc bash "$AUDIT" --root "$FIX" --state-dir "$ST" >"$TMP/out" 2>"$TMP/err" || rc=$?
check "usage-bad-stale-days-exit" "$rc" "2"
run_audit "$TMP/no-such-root" "$ST"
check "usage-missing-root-exit" "$rc" "2"

# 14. STATE_AUDIT_STATE_DIR env override; --state-dir beats it.
rc=0
STATE_AUDIT_STATE_DIR="$ST" bash "$AUDIT" --root "$FIX" >"$TMP/out" 2>"$TMP/err" || rc=$?
check "env-state-dir-exit" "$rc" "0"
rc=0
STATE_AUDIT_STATE_DIR="$TMP/no-such-state" bash "$AUDIT" --root "$FIX" --state-dir "$ST" >"$TMP/out" 2>"$TMP/err" || rc=$?
check "cli-beats-env-exit" "$rc" "0"
has "cli-beats-env-ok" "$TMP/out" "state-audit: OK (0 findings)"

# 15. Read-only: a findings run mutates nothing in the state dir.
ST="$TMP/state7"
before="$(cd "$ST" && find . -type f -exec md5sum {} + | sort && find . -type f -exec stat -c '%n %Y' {} + | sort)"
run_audit "$TMP/root7" "$ST"
after="$(cd "$ST" && find . -type f -exec md5sum {} + | sort && find . -type f -exec stat -c '%n %Y' {} + | sort)"
check "readonly-exit" "$rc" "1"
check "readonly-unchanged" "$after" "$before"

# 16. STATE_AUDIT_STALE_DAYS leading zeros parse as decimal: 08 = 8 (bare
#     arithmetic errors on the invalid octal), 010 = 10 (not octal 8),
#     0 = threshold now (even a recent row is stale).
FIX="$TMP/root16"; make_root "$FIX"; ST="$TMP/state16"; make_state "$ST"
printf '%s\n' "$Q_HEADER" >"$ST/repo-queue.tsv"
qrow "$ST/repo-queue.tsv" alpha/beta told30 queued "$OLD30"
qrow "$ST/repo-queue.tsv" alpha/beta t9 queued "$OLD9"
qrow "$ST/repo-queue.tsv" alpha/beta trecent queued "$RECENT"
payload "$ST" "alpha__beta__told30"
payload "$ST" "alpha__beta__t9"
payload "$ST" "alpha__beta__trecent"
rc=0
STATE_AUDIT_STALE_DAYS=08 bash "$AUDIT" --root "$FIX" --state-dir "$ST" >"$TMP/out" 2>"$TMP/err" || rc=$?
check "stale-days-08-exit" "$rc" "1"
has "stale-days-08-finding" "$TMP/out" "ticket=told30"
has "stale-days-08-normalized" "$TMP/out" "stale_days=8 "
hasnt "stale-days-08-no-usage-fail" "$TMP/err" "state-audit: FAIL"
hasnt "stale-days-08-recent-clean" "$TMP/out" "ticket=trecent "
rc=0
STATE_AUDIT_STALE_DAYS=010 bash "$AUDIT" --root "$FIX" --state-dir "$ST" >"$TMP/out" 2>"$TMP/err" || rc=$?
check "stale-days-010-exit" "$rc" "1"
has "stale-days-010-old30" "$TMP/out" "ticket=told30"
hasnt "stale-days-010-not-octal" "$TMP/out" "ticket=t9 "
rc=0
STATE_AUDIT_STALE_DAYS=0 bash "$AUDIT" --root "$FIX" --state-dir "$ST" >"$TMP/out" 2>"$TMP/err" || rc=$?
check "stale-days-0-exit" "$rc" "1"
has "stale-days-0-recent" "$TMP/out" "ticket=trecent "
has "stale-days-0-normalized" "$TMP/out" "stale_days=0 "

# 17. Queue status enum: status outside queued|running|done|blocked
#     (bogus value, and empty) is a malformed-row; valid done row passes
#     and malformed rows raise no stale/unresolvable findings.
FIX="$TMP/root17"; make_root "$FIX"; ST="$TMP/state17"; make_state "$ST"
printf '%s\n' "$Q_HEADER" >"$ST/repo-queue.tsv"
qrow "$ST/repo-queue.tsv" alpha/beta tbogus pending "$RECENT"
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
  alpha/beta tempty build build "" "$RECENT" "$RECENT" - - >>"$ST/repo-queue.tsv"
qrow "$ST/repo-queue.tsv" alpha/beta tok "done" "$RECENT"
run_audit "$FIX" "$ST"
check "status-enum-exit" "$rc" "1"
has "status-enum-bogus" "$TMP/out" "FINDING malformed-row repo-queue.tsv line=2 cols=9 status=pending"
has "status-enum-empty" "$TMP/out" "FINDING malformed-row repo-queue.tsv line=3 cols=9 status="
hasnt "status-enum-no-stale" "$TMP/out" "FINDING stale-queue"
hasnt "status-enum-no-unresolvable" "$TMP/out" "FINDING unresolvable-row"

# 18. Orphan-lock exemptions: platform slug and workspace.conf service
#     dirs (raw, exec-slug, and queue-slug forms) never flag by age with
#     no queue row; unknown aged locks (incl. one named only in a
#     commented conf line) still flag.
FIX="$TMP/root18"; make_root "$FIX"; ST="$TMP/state18"; make_state "$ST"
mkdir -p "$FIX/scripts"
printf '# WORKSPACE_SLUG=test\nsvc-dir|git@example.com:org/svc-dir.git\norg/svcx|git@example.com:org/svcx.git\n# commented|git@example.com:org/commented.git\n' \
  >"$FIX/scripts/workspace.conf"
printf '%s\n' "$Q_HEADER" >"$ST/repo-queue.tsv"
for lk in platform svc-dir org_svcx org__svcx; do
  : >"$ST/repo-$lk.lock"; touch -d "@$OLD30" "$ST/repo-$lk.lock"
done
run_audit "$FIX" "$ST"
check "lock-exempt-exit" "$rc" "0"
has "lock-exempt-ok" "$TMP/out" "state-audit: OK (0 findings)"
: >"$ST/repo-ghost2.lock"; touch -d "@$OLD30" "$ST/repo-ghost2.lock"
: >"$ST/repo-commented.lock"; touch -d "@$OLD30" "$ST/repo-commented.lock"
run_audit "$FIX" "$ST"
check "lock-exempt-unknown-exit" "$rc" "1"
has "lock-unknown-finding" "$TMP/out" "FINDING orphan-lock file=repo-ghost2.lock"
has "lock-commented-finding" "$TMP/out" "FINDING orphan-lock file=repo-commented.lock"
hasnt "lock-exempt-platform" "$TMP/out" "file=repo-platform.lock"
hasnt "lock-exempt-svc-dir" "$TMP/out" "file=repo-svc-dir.lock"
hasnt "lock-exempt-exec-slug" "$TMP/out" "file=repo-org_svcx.lock"
hasnt "lock-exempt-queue-slug" "$TMP/out" "file=repo-org__svcx.lock"

# 19. Real repo root: never crashes (exit 0 clean or 1 genuine findings;
#     never assert clean on real historical state).
rc=0
bash "$AUDIT" --root "$REPO_ROOT" >"$TMP/out" 2>"$TMP/err" || rc=$?
case "$rc" in
  0|1) pass=$((pass+1)); printf 'ok   %s\n' "real-root-rc-$rc" ;;
  *) fail=$((fail+1)); printf 'FAIL %s\n  got rc=%s want 0|1\n' "real-root-no-crash" "$rc" ;;
esac
hasnt "real-root-no-usage-fail" "$TMP/err" "state-audit: FAIL"

# 20. Generations: bogus lane only in .1.gz flagged with gz file ref;
#     clean current file does not mask it.
FIX="$TMP/root20"; make_root "$FIX"; ST="$TMP/state20"; make_state "$ST"
printf '%s\n' "$DLOG_HEADER" >"$ST/dispatch-log.tsv"
{ printf '%s\n' "$DLOG_HEADER"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$RECENT" "2026-01-01T00:00:00Z" nope-lane build m v t-gz build "" platform /ws LOW
} | gzip -c >"$ST/dispatch-log.tsv.1.gz"
run_audit "$FIX" "$ST"
check "gz1-unknown-lane-exit" "$rc" "1"
has "gz1-unknown-lane-finding" "$TMP/out" "FINDING unknown-lane lane=nope-lane"
has "gz1-unknown-lane-file" "$TMP/out" "ticket=t-gz line=2 file=dispatch-log.tsv.1.gz"

# 21. Generations: malformed row only in .2.gz flagged with gz file ref.
FIX="$TMP/root21"; make_root "$FIX"; ST="$TMP/state21"; make_state "$ST"
printf '%s\n' "$DLOG_HEADER" >"$ST/dispatch-log.tsv"
{ printf '%s\n' "$DLOG_HEADER"
  printf '123\t2026-01-01T00:00:00Z\tbuild\n'
} | gzip -c >"$ST/dispatch-log.tsv.2.gz"
run_audit "$FIX" "$ST"
check "gz2-malformed-exit" "$rc" "1"
has "gz2-malformed-finding" "$TMP/out" "FINDING malformed-row dispatch-log.tsv.2.gz line=2 cols=3"

# 22. Generations: current file absent but .1.gz present is still audited.
FIX="$TMP/root22"; make_root "$FIX"; ST="$TMP/state22"; make_state "$ST"
{ printf '%s\n' "$DLOG_HEADER"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$RECENT" "2026-01-01T00:00:00Z" nope-lane build m v t-gzonly build "" platform /ws LOW
} | gzip -c >"$ST/dispatch-log.tsv.1.gz"
run_audit "$FIX" "$ST"
check "gzonly-unknown-lane-exit" "$rc" "1"
has "gzonly-unknown-lane-finding" "$TMP/out" "FINDING unknown-lane lane=nope-lane"
has "gzonly-unknown-lane-file" "$TMP/out" "ticket=t-gzonly line=2 file=dispatch-log.tsv.1.gz"

if [ "$fail" -gt 0 ]; then
  echo "state-audit.test: $fail FAIL, $pass pass"
  exit 1
fi
echo "state-audit.test: PASS ($pass checks)"
