#!/usr/bin/env bash
# Offline tests for scripts/repo-queue.sh. Builds a temp root with a
# workspace.conf, two service main dirs, and an isolated queue state.
# No network, no runner.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

export ROLE_SCOPE_ALLOW_TESTS=1 # sonnet-audit-2 P2-1: env-hook seams (OWNER_CONFIRM_GH_BIN/GH_AGENT_BIN/GH_BIN/GH_AGENT) honored only under this flag
QUEUE="$HERE/repo-queue.sh"

TMP="$(mktemp -d /tmp/repo-queue-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

mkdir -p "$TMP/scripts" "$TMP/svc-a" "$TMP/svc-b"
cp "$HERE/main-dir.sh" "$TMP/scripts/main-dir.sh"
cp "$HERE/queue-lib.sh" "$TMP/scripts/queue-lib.sh"
printf 'svc-a|git@example.com:org/svc-a.git\nsvc-b|git@example.com:org/svc-b.git\n# OWNER_CONFIRM_USER=test-owner\n' >"$TMP/scripts/workspace.conf"
git init -q "$TMP/svc-a" 2>/dev/null
git init -q "$TMP/svc-b" 2>/dev/null

# Fake ROOT: repo-queue.sh derives ROOT from its own path, so run the
# fixture copy. State isolated via REPO_QUEUE_STATE.
cp "$QUEUE" "$TMP/scripts/repo-queue.sh"
Q="$TMP/scripts/repo-queue.sh"
export REPO_QUEUE_STATE="$TMP/state"

PASS=0; FAIL_COUNT=0
expect_pass() { # <name> <args...>
  local name="$1"; shift
  if bash "$Q" "$@" >/dev/null 2>"$TMP/$name.err"; then
    echo "ok: $name (pass as expected)"; PASS=$((PASS+1))
  else
    echo "NOT OK: $name should PASS but failed:"; cat "$TMP/$name.err"; FAIL_COUNT=$((FAIL_COUNT+1))
  fi
}
expect_fail() { # <name> [pattern] <args...>
  local name="$1" pat="$2"; shift 2
  if bash "$Q" "$@" >/dev/null 2>"$TMP/$name.err"; then
    echo "NOT OK: $name should FAIL but passed"; FAIL_COUNT=$((FAIL_COUNT+1))
  else
    if [ -n "$pat" ] && ! grep -qF -- "$pat" "$TMP/$name.err"; then
      echo "NOT OK: $name failed without message [$pat]:"; cat "$TMP/$name.err"; FAIL_COUNT=$((FAIL_COUNT+1))
    else
      echo "ok: $name (failed as expected)"; PASS=$((PASS+1))
    fi
  fi
}

# 1. enqueue stores row + brief + args (multi-line brief safe).
printf 'line1\nline2\nline3\n' >"$TMP/brief.txt"
expect_pass "enqueue-brief-file" enqueue --repo svc-a --ticket t1 --lane build --task-class build --dir "$TMP/svc-a" --brief-file "$TMP/brief.txt"
[ "$(cat "$TMP/state/queue/svc-a__t1.brief")" = "$(printf 'line1\nline2\nline3')" ] || { echo "NOT OK: brief file content wrong"; FAIL_COUNT=$((FAIL_COUNT+1)); }
printf -- '--lane\nbuild\n--ticket\nt1\n--task-class\nbuild\n--dir\n%s/svc-a\n' "$TMP" | cmp -s - "$TMP/state/queue/svc-a__t1.args" || { echo "NOT OK: args file wrong"; cat "$TMP/state/queue/svc-a__t1.args"; FAIL_COUNT=$((FAIL_COUNT+1)); }
# 2. duplicate enqueue refused.
expect_fail "enqueue-dup" "already queued" enqueue --repo svc-a --ticket t1 --lane build --task-class build --dir "$TMP/svc-a" --brief "again"
# 3. bad ticket refused.
expect_fail "enqueue-bad-ticket" "kebab-case" enqueue --repo svc-a --ticket "Bad Ticket" --lane build --task-class build --dir "$TMP/svc-a" --brief "x"
# 4. bad task-class refused.
expect_fail "enqueue-bad-class" "--task-class must be" enqueue --repo svc-a --ticket t-bad --lane build --task-class nope --dir "$TMP/svc-a" --brief "x"
# 5. dir/repo mismatch refused (--dir must be the repo main dir).
expect_fail "enqueue-dir-mismatch" "not the main dir" enqueue --repo svc-a --ticket t2 --lane build --task-class build --dir "$TMP/svc-b" --brief "x"
# 6. unknown repo refused.
expect_fail "enqueue-unknown-repo" "unknown repo" enqueue --repo ghost --ticket t3 --lane build --task-class build --dir "$TMP/svc-a" --brief "x"
# 7. start queued -> running.
expect_pass "start-ok" start --repo svc-a --ticket t1 --pid "$$"
# 8. second start for same repo refused while running.
expect_pass "enqueue-t4" enqueue --repo svc-a --ticket t4 --lane build --task-class build --dir "$TMP/svc-a" --brief "second"
expect_fail "start-repo-busy" "already running" start --repo svc-a --ticket t4 --pid "$$"
# 9. finish running -> done, brief cleaned.
expect_pass "finish-ok" finish --repo svc-a --ticket t1
[ ! -f "$TMP/state/queue/svc-a__t1.brief" ] || { echo "NOT OK: brief not cleaned on finish"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -f "$TMP/state/queue/svc-a__t1.args" ] || { echo "NOT OK: args not cleaned on finish"; FAIL_COUNT=$((FAIL_COUNT+1)); }
# 10. start now free works.
expect_pass "start-after-finish" start --repo svc-a --ticket t4 --pid "$$"
# 11. block running -> blocked.
expect_pass "block-ok" block --repo svc-a --ticket t4 --reason "needs owner"
# 12. unblock -> queued.
expect_pass "unblock-ok" unblock --repo svc-a --ticket t4
grep -qE "^ts_epoch=[0-9]+$" "$TMP/state/queue/svc-a__t4.unblocked" 2>/dev/null || { echo "NOT OK: unblock must write .unblocked manual-retry marker ([$(cat "$TMP/state/queue/svc-a__t4.unblocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if grep -qE "^ts_epoch=[0-9]+$" "$TMP/state/queue/svc-a__t4.unblocked" 2>/dev/null; then echo "ok: unblock-writes-retry-marker"; PASS=$((PASS+1)); fi
# 13. requeue blocked -> queued.
expect_pass "block-again" block --repo svc-a --ticket t4
expect_pass "requeue-ok" requeue --repo svc-a --ticket t4
if grep -qE "^ts_epoch=[0-9]+$" "$TMP/state/queue/svc-a__t4.unblocked" 2>/dev/null; then echo "ok: requeue-writes-retry-marker"; PASS=$((PASS+1)); else echo "NOT OK: requeue must write .unblocked manual-retry marker"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
# 14. requeue queued refused.
expect_fail "requeue-queued" "need running|blocked" requeue --repo svc-a --ticket t4
# 15. stale-sweep requeues dead-pid running rows.
expect_pass "start-t4" start --repo svc-a --ticket t4 --pid 1
if kill -0 1 2>/dev/null; then echo "skip: pid 1 alive, stale check weak"; else :; fi
expect_pass "stale-sweep" stale-sweep
grep -qP "^svc-a\tt4\t.*\tqueued\t" "$TMP/state/repo-queue.tsv" || { echo "NOT OK: stale row not requeued"; cat "$TMP/state/repo-queue.tsv"; FAIL_COUNT=$((FAIL_COUNT+1)); }
# 16. live pid rows survive stale-sweep.
expect_pass "start-live" start --repo svc-a --ticket t4 --pid "$$"
expect_pass "stale-sweep-live" stale-sweep
grep -qP "^svc-a\tt4\t.*\trunning\t" "$TMP/state/repo-queue.tsv" || { echo "NOT OK: live row swept"; FAIL_COUNT=$((FAIL_COUNT+1)); }
expect_pass "finish-t4" finish --repo svc-a --ticket t4
# 17. re-enqueue after done replaces history.
expect_pass "enqueue-after-done" enqueue --repo svc-a --ticket t4 --lane build --task-class build --dir "$TMP/svc-a" --brief "redo"
# 18. reviews sort before builds in list.
expect_pass "enqueue-build" enqueue --repo svc-b --ticket b1 --lane build --task-class build --dir "$TMP/svc-b" --brief "b"
sleep 1
expect_pass "enqueue-review" enqueue --repo svc-b --ticket r1 --lane review --task-class review --dir "$TMP/svc-b" --brief "r"
FIRST="$(bash "$Q" list --repo svc-b | tail -n +2 | head -n 1 | cut -f2)"
[ "$FIRST" = "r1" ] || { echo "NOT OK: review not first in list (got $FIRST)"; FAIL_COUNT=$((FAIL_COUNT+1)); }
# 19. status counts.
bash "$Q" status --repo svc-b | grep -q "queued=2" || { echo "NOT OK: status counts wrong"; bash "$Q" status --repo svc-b; FAIL_COUNT=$((FAIL_COUNT+1)); }
# 20. done rows kept: finish writes done status.
expect_pass "start-b1" start --repo svc-b --ticket b1 --pid "$$"
expect_pass "finish-b1" finish --repo svc-b --ticket b1
bash "$Q" list --repo svc-b | grep -qP "\bdone\b" || { echo "NOT OK: done row missing"; FAIL_COUNT=$((FAIL_COUNT+1)); }
# 21. platform repo maps to root.
mkdir -p "$TMP/scripts" # already there; root itself is the platform dir
expect_pass "enqueue-platform" enqueue --repo platform --ticket brain-1 --lane build --task-class platform --dir "$TMP" --brief "brain work"
bash "$Q" list --repo platform | grep -q "brain-1" || { echo "NOT OK: platform row missing"; FAIL_COUNT=$((FAIL_COUNT+1)); }
# 22. start requires an explicit --pid (no PPID default; stale-sweep would
# reap a subshell pid immediately). Omitted, '-', non-numeric, and 0 fail.
expect_pass "enqueue-nopid" enqueue --repo svc-a --ticket nopid-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "x"
expect_fail "start-nopid-rejected" "--pid is required" start --repo svc-a --ticket nopid-1
expect_fail "start-nopid-zero" "--pid must be numeric" start --repo svc-a --ticket nopid-1 --pid 0
expect_pass "start-nopid-explicit" start --repo svc-a --ticket nopid-1 --pid "$$"
pid_field="$(awk -F'\t' 'NR > 1 && $1 == "svc-a" && $2 == "nopid-1" { print $8 }' "$TMP/state/repo-queue.tsv")"
case "$pid_field" in ''|-|*[!0-9]*) echo "NOT OK: default pid not numeric (got [$pid_field])"; FAIL_COUNT=$((FAIL_COUNT+1)) ;; esac
expect_pass "finish-nopid" finish --repo svc-a --ticket nopid-1
# 23. explicit --pid - or non-numeric rejected.
expect_pass "enqueue-dashpid" enqueue --repo svc-a --ticket dashpid-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "x"
expect_fail "pid-dash-rejected" "--pid must be numeric" start --repo svc-a --ticket dashpid-1 --pid -
expect_fail "pid-alpha-rejected" "--pid must be numeric" start --repo svc-a --ticket dashpid-1 --pid abc
expect_pass "start-dashpid-ok" start --repo svc-a --ticket dashpid-1 --pid "$$"
expect_pass "finish-dashpid" finish --repo svc-a --ticket dashpid-1
# 24. cross-repo same ticket: payloads namespaced by repo, no overwrite.
expect_pass "enqueue-xrepo-a" enqueue --repo svc-a --ticket shared-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "brief A"
expect_pass "enqueue-xrepo-b" enqueue --repo svc-b --ticket shared-1 --lane build --task-class build --dir "$TMP/svc-b" --brief "brief B"
[ "$(cat "$TMP/state/queue/svc-a__shared-1.brief")" = "brief A" ] || { echo "NOT OK: svc-a payload clobbered"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$(cat "$TMP/state/queue/svc-b__shared-1.brief")" = "brief B" ] || { echo "NOT OK: svc-b payload clobbered"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qxF -- "$TMP/svc-a" "$TMP/state/queue/svc-a__shared-1.args" || { echo "NOT OK: svc-a args wrong"; cat "$TMP/state/queue/svc-a__shared-1.args"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qxF -- "$TMP/svc-b" "$TMP/state/queue/svc-b__shared-1.args" || { echo "NOT OK: svc-b args wrong"; cat "$TMP/state/queue/svc-b__shared-1.args"; FAIL_COUNT=$((FAIL_COUNT+1)); }
echo "ok: xrepo-payloads-namespaced"; PASS=$((PASS+1))
expect_pass "start-xrepo-a" start --repo svc-a --ticket shared-1 --pid "$$"
expect_pass "start-xrepo-b" start --repo svc-b --ticket shared-1 --pid "$$"
expect_pass "finish-xrepo-a" finish --repo svc-a --ticket shared-1
expect_pass "finish-xrepo-b" finish --repo svc-b --ticket shared-1
[ ! -e "$TMP/state/queue/svc-a__shared-1.brief" ] && [ ! -e "$TMP/state/queue/svc-b__shared-1.brief" ] || { echo "NOT OK: xrepo payloads not cleaned"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# 25. pump starttime pin (audit3 #5): a live pid with a bogus recorded
#     pump starttime requeues; the real starttime keeps the row running.
# shellcheck disable=SC1091
. "$TMP/scripts/queue-lib.sh"
my_line="$(proc_state_start "$$")"
real_start="${my_line##* }"
expect_pass "enqueue-pstart" enqueue --repo svc-a --ticket pstart-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "pin"
expect_pass "start-pstart-bogus" start --repo svc-a --ticket pstart-1 --pid "$$" --pump-starttime 1
expect_pass "sweep-pstart-bogus" stale-sweep
grep -qP "^svc-a\tpstart-1\t.*\tqueued\t" "$TMP/state/repo-queue.tsv" || { echo "NOT OK: bogus-starttime row not requeued"; cat "$TMP/state/repo-queue.tsv"; FAIL_COUNT=$((FAIL_COUNT+1)); }
expect_pass "start-pstart-real" start --repo svc-a --ticket pstart-1 --pid "$$" --pump-starttime "$real_start"
expect_pass "sweep-pstart-real" stale-sweep
grep -qP "^svc-a\tpstart-1\t.*\trunning\t" "$TMP/state/repo-queue.tsv" || { echo "NOT OK: real-starttime row swept"; cat "$TMP/state/repo-queue.tsv"; FAIL_COUNT=$((FAIL_COUNT+1)); }
expect_pass "finish-pstart" finish --repo svc-a --ticket pstart-1
expect_fail "pump-starttime-alpha" "must be numeric" start --repo svc-a --ticket pstart-1 --pid "$$" --pump-starttime abc

# 26. proc_state_start with spaces/parens in comm (audit3 #7): state and
#     starttime still parse to the post-last-')' tokens.
if command -v python3 >/dev/null 2>&1; then
  python3 -c 'import ctypes,time; ctypes.CDLL("libc.so.6").prctl(15, b"a b (x)", 0, 0, 0); time.sleep(20)' &
  cpid=$!
  sleep 0.5
  got_line="$(proc_state_start "$cpid")"
  got_state="${got_line%% *}"; got_start="${got_line##* }"
  want_start="$(awk '{i=index($0,")"); s=substr($0,i+2); n=split(s,a," "); print a[20]}' "/proc/$cpid/stat")"
  if [ "$got_state" = "S" ] && [ "$got_start" = "$want_start" ] && [ -n "$got_start" ] && pid_alive "$cpid" "$got_start"; then
    echo "ok: proc-stat-comm-spaces"; PASS=$((PASS+1))
  else
    echo "NOT OK: comm-space parse got [$got_line] want S $want_start"; FAIL_COUNT=$((FAIL_COUNT+1))
  fi
  kill "$cpid" 2>/dev/null || true
  wait "$cpid" 2>/dev/null || true
else
  echo "skip: proc-stat-comm-spaces (no python3)"
fi

# 27. stale-sweep of a done,0 sidecar BLOCKS (post-run critics not run):
# row blocked, reason written, brief/args kept, sidecar gone.
expect_pass "enqueue-sweepdone" enqueue --repo svc-a --ticket sweepdone-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "swept done"
expect_pass "start-sweepdone" start --repo svc-a --ticket sweepdone-1 --pid 999997
printf '999997\t1\tsweepjob\tdone,0\n' >"$TMP/state/queue/svc-a__sweepdone-1.running"
expect_pass "sweep-done0-blocks" stale-sweep
grep -qP "^svc-a\tsweepdone-1\t.*\tblocked\t" "$TMP/state/repo-queue.tsv" || { echo "NOT OK: sweepdone-1 not blocked"; cat "$TMP/state/repo-queue.tsv"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "swept done,0; post-run critics not run; inspect then finish" "$TMP/state/queue/svc-a__sweepdone-1.blocked" 2>/dev/null || { echo "NOT OK: sweepdone-1 block reason wrong ([$(cat "$TMP/state/queue/svc-a__sweepdone-1.blocked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ -f "$TMP/state/queue/svc-a__sweepdone-1.brief" ] && [ -f "$TMP/state/queue/svc-a__sweepdone-1.args" ] || { echo "NOT OK: sweepdone-1 payloads must survive sweep-block"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -f "$TMP/state/queue/svc-a__sweepdone-1.running" ] || { echo "NOT OK: sweepdone-1 sidecar must be gone"; FAIL_COUNT=$((FAIL_COUNT+1)); }
echo "ok: sweep-done0-block-outcome"; PASS=$((PASS+1))

# 28. Finding 9: enqueue --owner-confirmation round-trips in args file.
expect_pass "enqueue-owner-confirmation" enqueue --repo svc-a --ticket hc-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "high risk" --owner-confirmation "org/svc-a#1"
oc_args=()
while IFS= read -r _oc_line || [ -n "${_oc_line:-}" ]; do oc_args+=("$_oc_line"); done <"$TMP/state/queue/svc-a__hc-1.args"
oc_val=""
for ((oc_i = 0; oc_i + 1 < ${#oc_args[@]}; oc_i++)); do
  if [ "${oc_args[$oc_i]}" = "--owner-confirmation" ]; then oc_val="${oc_args[$((oc_i + 1))]}"; fi
done
[ "$oc_val" = "org/svc-a#1" ] || { echo "NOT OK: owner-confirmation round-trip ([${oc_val}])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ "$oc_val" = "org/svc-a#1" ] && { echo "ok: owner-confirmation-round-trip"; PASS=$((PASS+1)); }
# 28b. Zero issue/comment ids refused (audit-p0 G5 fix): owner-confirm
# refuses org/repo#0 and ...#issuecomment-0 'unverified format' with
# zero gh calls (stub log stays empty); dispatch-guard refuses
# org/repo#0 offline exit 64.
cp "$HERE/owner-confirm.sh" "$HERE/dispatch-guard.sh" "$HERE/conf-lib.sh" "$HERE/dispatch-rules.sh" "$HERE/ledger-lib.sh" "$TMP/scripts/"
cp "$HERE/../routing.json" "$TMP/routing.json"
export GH_STUB_LOG="$TMP/gh-stub.log"
cat >"$TMP/gh-stub.sh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${GH_STUB_LOG:?missing GH_STUB_LOG}"
if [ "$*" = "api user --jq .login" ]; then printf '%s\n' "freb-bot"; exit 0; fi
if command -v python3 >/dev/null 2>&1; then
  python3 -c 'import json,os; print(json.dumps({"user": {"login": os.environ.get("STUB_OC_LOGIN", "test-owner")}, "body": os.environ.get("STUB_OC_BODY"), "title": os.environ.get("STUB_OC_TITLE", "")}))'
elif [ "${STUB_OC_BODY+x}" = "x" ]; then
  jq -n --arg l "${STUB_OC_LOGIN:-test-owner}" --arg b "$STUB_OC_BODY" --arg t "${STUB_OC_TITLE:-}" '{user: {login: $l}, body: $b, title: $t}'
else
  jq -n --arg l "${STUB_OC_LOGIN:-test-owner}" --arg t "${STUB_OC_TITLE:-}" '{user: {login: $l}, body: null, title: $t}'
fi
STUBEOF
chmod +x "$TMP/gh-stub.sh"
# shellcheck disable=SC1091
. "$TMP/scripts/owner-confirm.sh"
oc_zero_hash="$(printf '%s' 'oc-zero-brief' | sha256sum | awk '{print $1}')"
oc_zero_rc=0; : >"$TMP/gh-stub.log"
OWNER_CONFIRM_GH_BIN="$TMP/gh-stub.sh" owner_confirm_verified "org/repo#0" "org/repo" t-oc "$oc_zero_hash" >/dev/null 2>"$TMP/oc-zero.err" || oc_zero_rc=$?
if [ "$oc_zero_rc" -ne 0 ] && [ ! -s "$TMP/gh-stub.log" ] && grep -qF "unverified format" "$TMP/oc-zero.err"; then echo "ok: oc-lib-zero-shorthand-refused-no-call"; PASS=$((PASS+1)); else echo "NOT OK: oc-lib-zero-shorthand rc=$oc_zero_rc log=[$(cat "$TMP/gh-stub.log")] err:"; cat "$TMP/oc-zero.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
oc_zero_rc=0; : >"$TMP/gh-stub.log"
OWNER_CONFIRM_GH_BIN="$TMP/gh-stub.sh" owner_confirm_verified "https://github.com/org/repo/issues/5#issuecomment-0" "org/repo" t-oc "$oc_zero_hash" >/dev/null 2>"$TMP/oc-zero.err" || oc_zero_rc=$?
if [ "$oc_zero_rc" -ne 0 ] && [ ! -s "$TMP/gh-stub.log" ] && grep -qF "unverified format" "$TMP/oc-zero.err"; then echo "ok: oc-lib-zero-comment-refused-no-call"; PASS=$((PASS+1)); else echo "NOT OK: oc-lib-zero-comment rc=$oc_zero_rc log=[$(cat "$TMP/gh-stub.log")] err:"; cat "$TMP/oc-zero.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
oc_zero_rc=0
bash "$TMP/scripts/dispatch-guard.sh" --lane build --ticket abc-123 --task-class build --dir "$TMP/svc-a" --owner-confirmation "org/repo#0" >/dev/null 2>"$TMP/oc-zero-guard.err" || oc_zero_rc=$?
if [ "$oc_zero_rc" -eq 64 ] && grep -qF "must be a verified GitHub reference" "$TMP/oc-zero-guard.err"; then echo "ok: guard-zero-shorthand-refused-64"; PASS=$((PASS+1)); else echo "NOT OK: guard-zero-shorthand rc=$oc_zero_rc err:"; cat "$TMP/oc-zero-guard.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
expect_fail "owner-confirmation-tab" "must not contain" enqueue --repo svc-a --ticket hc-2 --lane build --task-class build --dir "$TMP/svc-a" --brief "x" --owner-confirmation "$(printf 'a\tb')"
expect_fail "owner-confirmation-newline" "must not contain" enqueue --repo svc-a --ticket hc-3 --lane build --task-class build --dir "$TMP/svc-a" --brief "x" --owner-confirmation "$(printf 'a\nb')"
# 28c. Canonical queued hash (S4 MUST): a newline-terminated brief file
# enqueued via --brief-file (stored .brief + args) hashes with ALL
# trailing newlines stripped -- printf '%s' "$(cat brief-file)" (the
# queued pump/supervisor $(cat) derivation) -- and that normalized hash
# is the one owner-confirm verification accepts; the raw file-bytes
# hash (trailing newlines kept) refuses.
printf 'queued brief line1\nline2\n\n\n' >"$TMP/brief-nl.txt"
printf '%s' "$(cat "$TMP/brief-nl.txt")" >"$TMP/brief-nl.norm"
_nl_norm_hash="$(printf '%s' "$(cat "$TMP/brief-nl.txt")" | sha256sum | awk '{print $1}')"
_nl_raw_hash="$(sha256sum "$TMP/brief-nl.txt" | awk '{print $1}')"
expect_pass "enqueue-brief-file-trailing-newlines" enqueue --repo svc-a --ticket hc-4 --lane build --task-class build --dir "$TMP/svc-a" --brief-file "$TMP/brief-nl.txt" --owner-confirmation "org/svc-a#1"
if cmp -s "$TMP/brief-nl.norm" "$TMP/state/queue/svc-a__hc-4.brief" && grep -qxF -- "--owner-confirmation" "$TMP/state/queue/svc-a__hc-4.args" && grep -qxF -- "org/svc-a#1" "$TMP/state/queue/svc-a__hc-4.args"; then echo "ok: queued-brief-stored-normalized-args-round-trip"; PASS=$((PASS+1)); else echo "NOT OK: queued brief/args normalization wrong"; cat "$TMP/state/queue/svc-a__hc-4.args" 2>/dev/null; FAIL_COUNT=$((FAIL_COUNT+1)); fi
oc_nl_rc=0; export STUB_OC_LOGIN="test-owner" STUB_OC_TITLE=""
STUB_OC_BODY="$(printf '%s-%s ticket=%s brief-%s=%s head=%s' SABO APPROVE hc-4 sha256 "$_nl_norm_hash" 0000000000000000000000000000000000000000)"; export STUB_OC_BODY
ROOT="$TMP" OWNER_CONFIRM_GH_BIN="$TMP/gh-stub.sh" owner_confirm_verified "org/svc-a#1" "org/svc-a" hc-4 "$_nl_norm_hash" "0000000000000000000000000000000000000000" >/dev/null 2>"$TMP/oc-nl.err" || oc_nl_rc=$?
if [ "$oc_nl_rc" -eq 0 ] && [ "$_nl_norm_hash" != "$_nl_raw_hash" ]; then echo "ok: queued-canonical-hash-accepted"; PASS=$((PASS+1)); else echo "NOT OK: queued-canonical-hash rc=$oc_nl_rc err:"; cat "$TMP/oc-nl.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
oc_nl_rc=0; STUB_OC_BODY="$(printf '%s-%s ticket=%s brief-%s=%s head=%s' SABO APPROVE hc-4 sha256 "$_nl_raw_hash" 0000000000000000000000000000000000000000)"; export STUB_OC_BODY
ROOT="$TMP" OWNER_CONFIRM_GH_BIN="$TMP/gh-stub.sh" owner_confirm_verified "org/svc-a#1" "org/svc-a" hc-4 "$_nl_norm_hash" "0000000000000000000000000000000000000000" >/dev/null 2>"$TMP/oc-nl-raw.err" || oc_nl_rc=$?
export STUB_OC_BODY=""
if [ "$oc_nl_rc" -ne 0 ] && grep -qF "missing required approval phrase" "$TMP/oc-nl-raw.err"; then echo "ok: queued-raw-bytes-hash-refused"; PASS=$((PASS+1)); else echo "NOT OK: queued-raw-bytes-hash rc=$oc_nl_rc err:"; cat "$TMP/oc-nl-raw.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi

# 29. Finding 11: .blocked removed on requeue, finish (from blocked), and
# enqueue replacing a done row.
expect_pass "enqueue-blockclean" enqueue --repo svc-a --ticket bc-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "block clean"
expect_pass "block-bc" block --repo svc-a --ticket bc-1 --reason "needs owner"
[ -f "$TMP/state/queue/svc-a__bc-1.blocked" ] || { echo "NOT OK: bc-1 .blocked missing after block"; FAIL_COUNT=$((FAIL_COUNT+1)); }
expect_pass "requeue-bc" requeue --repo svc-a --ticket bc-1
[ ! -e "$TMP/state/queue/svc-a__bc-1.blocked" ] || { echo "NOT OK: .blocked survived requeue"; FAIL_COUNT=$((FAIL_COUNT+1)); }
expect_pass "block-bc-again" block --repo svc-a --ticket bc-1 --reason "needs owner again"
expect_pass "finish-blocked-bc" finish --repo svc-a --ticket bc-1
[ ! -e "$TMP/state/queue/svc-a__bc-1.blocked" ] || { echo "NOT OK: .blocked survived finish from blocked"; FAIL_COUNT=$((FAIL_COUNT+1)); }
printf 'stale reason\n' >"$TMP/state/queue/svc-a__bc-1.blocked"
expect_pass "enqueue-after-done-bc" enqueue --repo svc-a --ticket bc-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "redo"
[ ! -e "$TMP/state/queue/svc-a__bc-1.blocked" ] || { echo "NOT OK: stale .blocked survived enqueue replacing done"; FAIL_COUNT=$((FAIL_COUNT+1)); }
echo "ok: blocked-cleanup"; PASS=$((PASS+1))

# 30. park (M1c): queued|running -> queued with .parked reason+ts, no
# .blocked, .running dropped; invalid states exit 64. finish/block and
# enqueue-replacing-done also clear .parked (implicit unpark).
expect_pass "enqueue-park" enqueue --repo svc-a --ticket park-1 --lane build --task-class build --dir "$TMP/svc-a" --brief "park me"
expect_pass "park-queued" park --repo svc-a --ticket park-1 --reason "dispatch-guard: FAIL: quota max=97% >= crit 95%"
grep -qP "^svc-a\tpark-1\t.*\tqueued\t" "$TMP/state/repo-queue.tsv" || { echo "NOT OK: park-1 not queued after park from queued"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ -f "$TMP/state/queue/svc-a__park-1.parked" ] || { echo "NOT OK: park-1 .parked missing after park from queued"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "quota max=97%" "$TMP/state/queue/svc-a__park-1.parked" 2>/dev/null || { echo "NOT OK: park-1 .parked reason wrong ([$(cat "$TMP/state/queue/svc-a__park-1.parked" 2>/dev/null)])"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qE "^ts_epoch=[0-9]+$" "$TMP/state/queue/svc-a__park-1.parked" 2>/dev/null || { echo "NOT OK: park-1 .parked missing ts_epoch line"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qE "^ts_iso=[0-9]{4}-[0-9]{2}-[0-9]{2}T" "$TMP/state/queue/svc-a__park-1.parked" 2>/dev/null || { echo "NOT OK: park-1 .parked missing ts_iso line"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__park-1.blocked" ] || { echo "NOT OK: park-1 wrote .blocked"; FAIL_COUNT=$((FAIL_COUNT+1)); }
if [ ! -f "$TMP/state/queue/svc-a__park-1.brief" ] || [ ! -f "$TMP/state/queue/svc-a__park-1.args" ]; then echo "NOT OK: park-1 payloads must survive park"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
expect_pass "start-park1" start --repo svc-a --ticket park-1 --pid "$$"
printf '999\t1\tparkjob\n' >"$TMP/state/queue/svc-a__park-1.running"
expect_pass "park-running" park --repo svc-a --ticket park-1 --reason "quota snapshot stale/missing"
grep -qP "^svc-a\tpark-1\t.*\tqueued\t" "$TMP/state/repo-queue.tsv" || { echo "NOT OK: park-1 not queued after park from running"; FAIL_COUNT=$((FAIL_COUNT+1)); }
grep -qF "quota snapshot stale/missing" "$TMP/state/queue/svc-a__park-1.parked" 2>/dev/null || { echo "NOT OK: park-1 .parked not refreshed on re-park"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__park-1.running" ] || { echo "NOT OK: park-1 .running survived park"; FAIL_COUNT=$((FAIL_COUNT+1)); }
[ ! -e "$TMP/state/queue/svc-a__park-1.blocked" ] || { echo "NOT OK: park-1 wrote .blocked on park from running"; FAIL_COUNT=$((FAIL_COUNT+1)); }
echo "ok: park-from-queued-and-running"; PASS=$((PASS+1))
# invalid states: blocked, done, missing all refuse (exit 64 via fail).
expect_pass "block-park1" block --repo svc-a --ticket park-1 --reason "needs owner"
[ ! -e "$TMP/state/queue/svc-a__park-1.parked" ] || { echo "NOT OK: .parked survived block"; FAIL_COUNT=$((FAIL_COUNT+1)); }
expect_fail "park-blocked-refused" "cannot park" park --repo svc-a --ticket park-1 --reason "quota again"
expect_fail "park-missing-refused" "cannot park" park --repo svc-a --ticket park-ghost --reason "quota again"
expect_pass "finish-park1-blocked" finish --repo svc-a --ticket park-1
expect_fail "park-done-refused" "cannot park" park --repo svc-a --ticket park-1 --reason "quota again"
# finish + enqueue-replace clear a stale .parked (implicit unpark).
expect_pass "enqueue-park2" enqueue --repo svc-a --ticket park-2 --lane build --task-class build --dir "$TMP/svc-a" --brief "park finish"
expect_pass "park-park2" park --repo svc-a --ticket park-2 --reason "quota max=97%"
expect_pass "start-park2" start --repo svc-a --ticket park-2 --pid "$$"
expect_pass "finish-park2" finish --repo svc-a --ticket park-2
[ ! -e "$TMP/state/queue/svc-a__park-2.parked" ] || { echo "NOT OK: .parked survived finish"; FAIL_COUNT=$((FAIL_COUNT+1)); }
printf 'stale park reason\n' >"$TMP/state/queue/svc-a__park-2.parked"
expect_pass "enqueue-after-done-park2" enqueue --repo svc-a --ticket park-2 --lane build --task-class build --dir "$TMP/svc-a" --brief "redo park"
[ ! -e "$TMP/state/queue/svc-a__park-2.parked" ] || { echo "NOT OK: stale .parked survived enqueue replacing done"; FAIL_COUNT=$((FAIL_COUNT+1)); }
echo "ok: parked-cleanup"; PASS=$((PASS+1))

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
