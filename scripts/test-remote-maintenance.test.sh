#!/usr/bin/env bash
# Offline fixture tests for the remote maintenance seam: review-handoff,
# fetch surfaces, and the hostile-fixture fail-closed surfaces (session
# create, poll, permission/form gate, fetch, handoff, diff). No network.
# Run: bash scripts/test-remote-maintenance.test.sh
HERE="$(dirname "$0")"
# shellcheck disable=SC1091
source "$HERE/tests/remote-harness.sh"

# 30. review-handoff: final text + working diff + local commands, never applies.
case "$(grep -E 'fetch_diff |review-handoff' "${REMOTE_GREP_FILES[@]}" || true)" in
  "") check "handoff-uses-diff" "missing" "fetch_diff/review-handoff" ;;
  *) check "handoff-uses-diff" "yes" "yes" ;;
esac
set +e
tmp_out="$(mktemp)"
(
  load_password() { return 0; }
  api_get() { cat "$FIX/review-handoff.json"; }
  fetch_diff() { cat "$FIX/review-handoff.diff"; }
  cmd_review_handoff "sess-99" "/workspace/acme-app-999" >"$tmp_out" 2>&1
); code=$?
set -e
check "handoff-exit-zero" "$code" "0"
case "$(cat "$tmp_out")" in
  *"handoff done at /workspace/acme-app-999"*) check "handoff-final-text" "yes" "yes" ;;
  *) check "handoff-final-text" "$(cat "$tmp_out")" "*final text*" ;;
esac
case "$(cat "$tmp_out")" in
  *"new line"*) check "handoff-diff" "yes" "yes" ;;
  *) check "handoff-diff" "$(cat "$tmp_out")" "*diff*" ;;
esac
case "$(cat "$tmp_out")" in
  *"git apply"*) check "handoff-git-apply-hint" "yes" "yes" ;;
  *) check "handoff-git-apply-hint" "$(cat "$tmp_out")" "*git apply*" ;;
esac
case "$(cat "$tmp_out")" in
  *"--lane review"*) check "handoff-local-review-cmd" "yes" "yes" ;;
  *) check "handoff-local-review-cmd" "$(cat "$tmp_out")" "*--lane review*" ;;
esac
rm -f "$tmp_out"
set +e
out="$(env -u OPENCODE_RUNNER_PASSWORD OPENCODE_RUNNER_ENV=/nonexistent bash "$HERE/remote-opencode-exec.sh" review-handoff 2>&1)"; code=$?
check "handoff-missing-args-rejected" "$code" "64"
out="$(env -u OPENCODE_RUNNER_PASSWORD OPENCODE_RUNNER_ENV=/nonexistent bash "$HERE/remote-opencode-exec.sh" review-handoff sess-1 /tmp/nope 2>&1)"; code=$?
set -e
check "handoff-bad-dir-rejected" "$code" "64"

# Block 2 fix 1: blocked fetch returns 2 so cmd logs blocked (not timeout).
set +e
(
  create_session() { printf 'sess-fetch-blocked'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { return 0; }
  api_post() { return 0; }
  api_get() {
    case "$1" in
      */permission) cat "$FIX/permission-pending.json" ;;
      *) cat "$FIX/form-empty.json" ;;
    esac
  }
  WAIT_TIMEOUT=5 POLL_INTERVAL=0 do_fetch_repo "owner/repo" "" "opencode-go/minimax-m3.1-flash" "" >/dev/null 2>&1
); code=$?
set -e
check "blocked-fetch-returns-2" "$code" "2"
case "$(grep -E 'wait_session "\$sid" \|\| return' "${REMOTE_GREP_FILES[@]}" || true)" in
  "") check "fetch-propagates-wait-code" "missing" 'wait_session "$sid" || return' ;;
  *) check "fetch-propagates-wait-code" "yes" "yes" ;;
esac
set +e
tmp_blocked_state="$(mktemp -d)"
(
  export OPENCODE_EXEC_STATE="$tmp_blocked_state"
  acquire_repo_lock() { return 0; }
  load_password() { return 0; }
  do_fetch_repo() { return 2; }
  cmd_fetch "owner/repo" --model opencode-go/minimax-m3.1-flash >/dev/null 2>&1
); code=$?
set -e
check "blocked-fetch-exit-2" "$code" "2"
check "blocked-fetch-logs-blocked" "$(cut -f9 "$tmp_blocked_state/dispatch-log.tsv" | tail -n 1)" "blocked"
rm -rf "$tmp_blocked_state"

# Block 2 fix 2: run wait timeout exits 1 (return, not die) with sid logged.
if grep -q 'die "wait timeout' "${REMOTE_GREP_FILES[@]}"; then
  check "wait-timeout-no-die" "found-die" "return-1"
else
  check "wait-timeout-no-die" "yes" "yes"
fi
set +e
out="$(
  api_post() { return 1; }
  api_get() {
    case "$1" in
      */permission|*/form) cat "$FIX/permission-empty.json" ;;
      *) cat "$FIX/poll-empty.json" ;;
    esac
  }
  WAIT_TIMEOUT=0 POLL_INTERVAL=0 wait_session "sess-run-timeout-1" 2>&1
)"; code=$?
set -e
check "run-wait-timeout-exit-1" "$code" "1"
case "$out" in
  *timeout*"sess-run-timeout-1"*) check "run-wait-timeout-logs-sid" "yes" "yes" ;;
  *) check "run-wait-timeout-logs-sid" "$out" "*timeout*sess-run-timeout-1*" ;;
esac
set +e
tmp_timeout_state="$(mktemp -d)"
(
  export OPENCODE_EXEC_STATE="$tmp_timeout_state"
  acquire_repo_lock() { return 0; }
  load_password() { return 0; }
  do_fetch_repo() { printf 'sess-fetch-1 /workspace/owner_repo-1'; return 0; }
  create_session() { printf 'sess-run-1'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { return 0; }
  wait_session() { echo "remote-opencode-exec: wait timeout polling for assistant reply (session sess-run-1)" >&2; return 1; }
  cmd_run "owner/repo" --ticket t1 --model opencode-go/minimax-m3.1-flash -- 'do it' >/dev/null 2>&1
); code=$?
set -e
check "run-wait-timeout-cmd-exit-1" "$code" "1"
check "run-wait-timeout-cmd-logs-timeout" "$(cut -f9 "$tmp_timeout_state/dispatch-log.tsv" | tail -n 1)" "timeout"
rm -rf "$tmp_timeout_state"

# Block 2 fix 3: bad 200 permission/form fails closed (non-JSON / bad shape).
set +e
out="$(
  api_get() {
    case "$1" in
      */permission) printf 'not-json-200-ok' ;;
      *) cat "$FIX/form-empty.json" ;;
    esac
  }
  check_blocked_requests "sess-bad200-perm" 2>&1
)"; code=$?
set -e
check "bad-200-permission-fail-closed" "$code" "1"
case "$out" in
  *"sess-bad200-perm"*) check "bad-200-permission-mentions-sid" "yes" "yes" ;;
  *) check "bad-200-permission-mentions-sid" "$out" "*sess-bad200-perm*" ;;
esac
set +e
out="$(
  api_get() {
    case "$1" in
      */permission) printf '{"bogus":[]}' ;;
      *) cat "$FIX/form-empty.json" ;;
    esac
  }
  check_blocked_requests "sess-badshape-perm" 2>&1
)"; code=$?
set -e
check "bad-shape-permission-fail-closed" "$code" "1"
set +e
out="$(
  api_get() {
    case "$1" in
      */permission) cat "$FIX/permission-empty.json" ;;
      *) printf '{"data":"not-array"}' ;;
    esac
  }
  check_blocked_requests "sess-badshape-ques" 2>&1
)"; code=$?
set -e
check "bad-shape-form-fail-closed" "$code" "1"


# 36. Hostile fixtures (productize S10; landed, ex-IDEA-019 row deleted): truncated,
# corrupt, empty, and wrong-type runner bodies must fail closed through the
# same stub harness paths as the happy fixtures: nonzero exit, stderr naming
# the failure class + session id, dispatch log never claiming success (reason
# timeout/blocked, no last-run file), and no success artifacts on stdout.
# Direct extractors: hostile session/message bodies yield no id / no text.
check "hostile-session-truncated-no-id" \
  "$(session_id_of <"$FIX/hostile-truncated-session.json")" \
  ""
check "hostile-session-no-id-field" \
  "$(session_id_of <"$FIX/hostile-session-no-id.json")" \
  ""
check "hostile-session-empty-no-id" \
  "$(session_id_of <"$FIX/hostile-empty-message.json")" \
  ""
check "hostile-message-truncated-empty" \
  "$(last_assistant_text <"$FIX/hostile-truncated-message.json")" \
  ""
check "hostile-message-corrupt-empty" \
  "$(last_assistant_text <"$FIX/hostile-corrupt-message.json")" \
  ""
check "hostile-message-empty-empty" \
  "$(last_assistant_text <"$FIX/hostile-empty-message.json")" \
  ""
check "hostile-message-wrong-type-envelope-empty" \
  "$(last_assistant_text <"$FIX/hostile-wrong-type-envelope.json")" \
  ""
check "hostile-message-wrong-type-content-empty" \
  "$(last_assistant_text <"$FIX/hostile-wrong-type-content.json")" \
  ""

# Session create surface: no parseable id -> exit 1 naming the failure.
set +e
out="$(
  api_post() { cat "$FIX/hostile-truncated-session.json"; }
  create_session "/workspace" 2>&1
)"; code=$?
set -e
check "hostile-create-truncated-nonzero" "$code" "1"
case "$out" in
  *"session create returned no id"*) check "hostile-create-truncated-msg" "yes" "yes" ;;
  *) check "hostile-create-truncated-msg" "$out" "*session create returned no id*" ;;
esac
set +e
( api_post() { cat "$FIX/hostile-session-no-id.json"; }; create_session "/workspace" >/dev/null 2>&1 ); code=$?
set -e
check "hostile-create-no-id-nonzero" "$code" "1"

# Poll surface: hostile message bodies never complete -> poll timeout (1).
for hm in hostile-truncated-message hostile-corrupt-message hostile-empty-message; do
  set +e
  (
    api_get() {
      case "$1" in
        */permission|*/form) cat "$FIX/permission-empty.json" ;;
        *) cat "$FIX/$hm.json" ;;
      esac
    }
    WAIT_TIMEOUT=0 POLL_INTERVAL=0 poll_for_reply "sess-hostile-poll" >/dev/null 2>&1
  ); code=$?
  set -e
  check "hostile-poll-timeout-$hm" "$code" "1"
done

# Permission/form gate: truncated or wrong-type bodies abort (1) naming sid
# and the invalid-response class; the poll loop propagates that as blocked (2).
set +e
out="$(
  api_get() {
    case "$1" in
      */permission) cat "$FIX/hostile-truncated-permission.json" ;;
      *) cat "$FIX/form-empty.json" ;;
    esac
  }
  check_blocked_requests "sess-hostile-perm" 2>&1
)"; code=$?
set -e
check "hostile-permission-truncated-nonzero" "$code" "1"
case "$out" in
  *"sess-hostile-perm"*"permission check failed (invalid response)"*) check "hostile-permission-truncated-msg" "yes" "yes" ;;
  *) check "hostile-permission-truncated-msg" "$out" "*sess-hostile-perm*permission check failed (invalid response)*" ;;
esac
set +e
out="$(
  api_get() {
    case "$1" in
      */permission) cat "$FIX/permission-empty.json" ;;
      *) cat "$FIX/hostile-wrong-type-form.json" ;;
    esac
  }
  check_blocked_requests "sess-hostile-form" 2>&1
)"; code=$?
set -e
check "hostile-form-wrong-type-nonzero" "$code" "1"
case "$out" in
  *"sess-hostile-form"*"form check failed (invalid response)"*) check "hostile-form-wrong-type-msg" "yes" "yes" ;;
  *) check "hostile-form-wrong-type-msg" "$out" "*sess-hostile-form*form check failed (invalid response)*" ;;
esac
set +e
(
  api_get() {
    case "$1" in
      */permission) cat "$FIX/hostile-truncated-permission.json" ;;
      */form) cat "$FIX/form-empty.json" ;;
      *) cat "$FIX/poll-empty.json" ;;
    esac
  }
  WAIT_TIMEOUT=5 POLL_INTERVAL=0 poll_for_reply "sess-hostile-pollperm" >/dev/null 2>&1
); code=$?
set -e
check "hostile-poll-aborts-truncated-permission" "$code" "2"

# Permission/form gate: empty/whitespace bodies fail closed (jq -e exits 0
# on empty input, so the gate rejects empty bodies before the jq check).
for combo in permission-empty permission-whitespace form-empty form-whitespace; do
  set +e
  out="$(
    api_get() {
      case "$1" in
        */permission)
          case "$combo" in
            permission-*) cat "$FIX/hostile-$combo.json" ;;
            *) cat "$FIX/permission-empty.json" ;;
          esac ;;
        */form)
          case "$combo" in
            form-*) cat "$FIX/hostile-$combo.json" ;;
            *) cat "$FIX/form-empty.json" ;;
          esac ;;
      esac
    }
    check_blocked_requests "sess-hostile-$combo" 2>&1
  )"; code=$?
  set -e
  check "hostile-$combo-nonzero" "$code" "1"
  case "$combo" in
    permission-*) kind=permission ;;
    *) kind=form ;;
  esac
  case "$out" in
    *"sess-hostile-$combo"*"$kind check failed (empty response)"*) check "hostile-$combo-msg" "yes" "yes" ;;
    *) check "hostile-$combo-msg" "$out" "*sess-hostile-$combo*$kind check failed (empty response)*" ;;
  esac
done
set +e
(
  api_get() {
    case "$1" in
      */permission) cat "$FIX/hostile-permission-empty.json" ;;
      */form) cat "$FIX/form-empty.json" ;;
      *) cat "$FIX/v2-assistant-complete.json" ;;
    esac
  }
  WAIT_TIMEOUT=5 POLL_INTERVAL=0 poll_for_reply "sess-hostile-pollempty" >/dev/null 2>&1
); code=$?
set -e
check "hostile-poll-aborts-empty-permission" "$code" "2"
set +e
(
  api_get() {
    case "$1" in
      */permission) cat "$FIX/permission-empty.json" ;;
      */form) cat "$FIX/hostile-form-whitespace.json" ;;
      *) cat "$FIX/v2-assistant-complete.json" ;;
    esac
  }
  WAIT_TIMEOUT=5 POLL_INTERVAL=0 poll_for_reply "sess-hostile-pollwsform" >/dev/null 2>&1
); code=$?
set -e
check "hostile-poll-aborts-whitespace-form" "$code" "2"

# Fetch surface end-to-end (real do_fetch_repo + log_dispatch): hostile
# session-create and hostile message bodies exit nonzero, log reason
# "timeout" (never a success row), and leave no last-run artifact.
set +e
tmp_hostile_state="$(mktemp -d)"
out="$(
  export OPENCODE_EXEC_STATE="$tmp_hostile_state"
  acquire_repo_lock() { return 0; }
  load_password() { return 0; }
  api_post() { case "$1" in /api/session) cat "$FIX/hostile-truncated-session.json" ;; *) return 0 ;; esac; }
  api_get() { cat "$FIX/permission-empty.json"; }
  WAIT_TIMEOUT=0 POLL_INTERVAL=0 cmd_fetch "owner/repo" --model opencode-go/minimax-m3.1-flash 2>&1
)"; code=$?
set -e
check "hostile-fetch-session-truncated-exit" "$code" "1"
case "$out" in
  *"session create returned no id"*) check "hostile-fetch-session-truncated-msg" "yes" "yes" ;;
  *) check "hostile-fetch-session-truncated-msg" "$out" "*session create returned no id*" ;;
esac
check "hostile-fetch-session-truncated-logs-timeout" "$(cut -f9 "$tmp_hostile_state/dispatch-log.tsv" | tail -n 1)" "timeout"
if [ -e "$tmp_hostile_state/owner_repo/last-run.txt" ]; then
  check "hostile-fetch-session-no-last-run" "present" "absent"
else
  check "hostile-fetch-session-no-last-run" "absent" "absent"
fi
rm -rf "$tmp_hostile_state"
set +e
tmp_hostile_state="$(mktemp -d)"
out="$(
  export OPENCODE_EXEC_STATE="$tmp_hostile_state"
  acquire_repo_lock() { return 0; }
  load_password() { return 0; }
  api_post() { case "$1" in /api/session) printf '{"data":{"id":"sess-hostile-msg"}}' ;; *) return 0 ;; esac; }
  api_get() {
    case "$1" in
      */permission|*/form) cat "$FIX/permission-empty.json" ;;
      *) cat "$FIX/hostile-truncated-message.json" ;;
    esac
  }
  WAIT_TIMEOUT=0 POLL_INTERVAL=0 cmd_fetch "owner/repo" --model opencode-go/minimax-m3.1-flash 2>&1
)"; code=$?
set -e
check "hostile-fetch-message-truncated-exit" "$code" "1"
case "$out" in
  *"wait timeout"*"sess-hostile-msg"*) check "hostile-fetch-message-truncated-msg" "yes" "yes" ;;
  *) check "hostile-fetch-message-truncated-msg" "$out" "*wait timeout*sess-hostile-msg*" ;;
esac
check "hostile-fetch-message-truncated-logs-timeout" "$(cut -f9 "$tmp_hostile_state/dispatch-log.tsv" | tail -n 1)" "timeout"
if [ -e "$tmp_hostile_state/owner_repo/last-run.txt" ]; then
  check "hostile-fetch-message-no-last-run" "present" "absent"
else
  check "hostile-fetch-message-no-last-run" "absent" "absent"
fi
rm -rf "$tmp_hostile_state"

# Handoff surface: hostile message body -> die 1, no final/diff success output.
set +e
out="$(
  load_password() { return 0; }
  api_get() { cat "$FIX/hostile-truncated-message.json"; }
  fetch_diff() { printf 'diff-should-not-print'; }
  cmd_review_handoff "sess-hostile-handoff" "/workspace/acme-1" 2>&1
)"; code=$?
set -e
check "hostile-handoff-truncated-nonzero" "$code" "1"
case "$out" in
  *"review-handoff: empty assistant reply (session sess-hostile-handoff)"*) check "hostile-handoff-truncated-msg" "yes" "yes" ;;
  *) check "hostile-handoff-truncated-msg" "$out" "*review-handoff: empty assistant reply*sess-hostile-handoff*" ;;
esac
case "$out" in
  *"=== final"*|*"diff-should-not-print"*) check "hostile-handoff-no-success-output" "printed" "absent" ;;
  *) check "hostile-handoff-no-success-output" "absent" "absent" ;;
esac

# Handoff diff failure is fail-closed (productize review fix4): valid final
# reply + fetch_diff failure (real fetch_diff over the hostile truncated
# diff fixture via a curl stub) -> cmd_review_handoff nonzero, stderr
# names session + dir + diff-unavailable, final reply printed first for
# diagnosis, and NO local-apply template printed as success. (Existing
# happy-path handoff tests above assert no exit-0-on-diff-fail anywhere.)
set +e
out="$(
  load_password() { return 0; }
  api_get() { cat "$FIX/review-handoff.json"; }
  auth_config() { :; }
  curl() { cat "$FIX/hostile-truncated-diff.json"; }
  cmd_review_handoff "sess-handoff-diff-fail" "/workspace/acme-app-999" 2>&1
)"; code=$?
set -e
check "handoff-diff-fail-nonzero" "$code" "1"
case "$out" in
  *sess-handoff-diff-fail*"/workspace/acme-app-999"*"diff unavailable"*) check "handoff-diff-fail-msg" "yes" "yes" ;;
  *) check "handoff-diff-fail-msg" "$out" "*sess-handoff-diff-fail*/workspace/acme-app-999*diff unavailable*" ;;
esac
case "$out" in
  *"=== final (session sess-handoff-diff-fail) ==="*"handoff done at /workspace/acme-app-999"*) check "handoff-diff-fail-final-printed" "yes" "yes" ;;
  *) check "handoff-diff-fail-final-printed" "$out" "*=== final*handoff done*" ;;
esac
case "$out" in
  *"local apply"*|*"git apply"*) check "handoff-diff-fail-no-local-apply" "printed" "absent" ;;
  *) check "handoff-diff-fail-no-local-apply" "absent" "absent" ;;
esac

# Diff surface: truncated diff JSON -> fetch_diff nonzero with empty output
# (no partial diff handed to the caller as if it were whole).
set +e
out="$(
  auth_config() { :; }
  curl() { cat "$FIX/hostile-truncated-diff.json"; }
  fetch_diff "/tmp/x" 2>/dev/null
)"; code=$?
set -e
case "$code" in
  0) check "hostile-diff-truncated-nonzero" "0" "nonzero" ;;
  *) check "hostile-diff-truncated-nonzero" "nonzero" "nonzero" ;;
esac
check "hostile-diff-truncated-empty" "$out" ""

# Oversized payload: generated in-test (>1MB, truncated mid-string) rather
# than committed. Must extract nothing and time the poll out, like the
# small truncated fixture — never a partial-as-complete success.
tmp_big_msg="$(mktemp)"
{
  printf '{"data":[{"role":"assistant","type":"assistant","finish":"stop","content":"'
  head -c 1100000 /dev/zero | tr '\0' 'x'
} >"$tmp_big_msg"
if [ "$(wc -c <"$tmp_big_msg" | tr -d ' ')" -gt 1048576 ]; then
  check "hostile-oversized-generated-over-1mb" "yes" "yes"
else
  check "hostile-oversized-generated-over-1mb" "no" "yes"
fi
check "hostile-oversized-truncated-empty" \
  "$(last_assistant_text <"$tmp_big_msg")" \
  ""
set +e
(
  api_get() {
    case "$1" in
      */permission|*/form) cat "$FIX/permission-empty.json" ;;
      *) cat "$tmp_big_msg" ;;
    esac
  }
  WAIT_TIMEOUT=0 POLL_INTERVAL=0 poll_for_reply "sess-hostile-big" >/dev/null 2>&1
); code=$?
set -e
check "hostile-oversized-poll-timeout" "$code" "1"
rm -f "$tmp_big_msg"

remote_test_finish
