#!/usr/bin/env bash
# Offline fixture tests for the remote push seam: main-dir flow and prep,
# build-run dispatch gates, finish session -> marker -> scripted push ->
# verify -> dev PR, and the G7 scripted-push integration. No network
# (local bare-remote git fixtures only).
# Run: bash scripts/test-remote-push.test.sh
HERE="$(dirname "$0")"
# shellcheck disable=SC1091
source "$HERE/tests/remote-harness.sh"
# Isolate dispatch-outcomes.tsv (log_outcome) from the real state dir;
# suites that assert on state files export their own temp dir locally.
OPENCODE_EXEC_STATE="$(mktemp -d)"; export OPENCODE_EXEC_STATE

# 31. Remote build main-dir flow: branch naming, ref default, fixed prompt,
# path parse + verify. All offline (no runner contact).
check "maindir-branch-naming" \
  "$(maindir_branch_of abc123)" \
  "opencode/abc123"
set +e
maindir_branch_of "" >/dev/null 2>&1; code=$?
set -e
check "maindir-branch-ticket-required" "$code" "64"
set +e
maindir_branch_of "bad ticket" >/dev/null 2>&1; code=$?
set -e
check "maindir-branch-bad-ticket-rejected" "$code" "64"
check "maindir-ref-empty-auto" \
  "$(maindir_ref_of "")" \
  ""
check "maindir-ref-passthrough" \
  "$(maindir_ref_of "release/1.2")" \
  "release/1.2"
check "maindir-prompt-exact-ref" \
  "$(maindir_prompt_of abc123 "release/1.2")" \
  "In the main checkout: fetch origin (git fetch --prune). Require a clean tree (git status --porcelain must be empty); if dirty, do not edit anything and finish with final line SABO_RESULT status=blocked reason=dirty (nothing after the final line). If branch opencode/abc123 has commits not on release/1.2 (git log release/1.2..opencode/abc123 shows output), allow it only when refs/remotes/origin/opencode/abc123 exists, any recorded base (git config branch.opencode/abc123.opencodeBase) equals release/1.2, and all branch commits are already on origin (git rev-list --count origin/opencode/abc123..opencode/abc123 outputs 0) (clean re-run on the pushed branch: proceed to safe-attach below); otherwise do not edit anything and finish with final line SABO_RESULT status=blocked reason=branch-has-commits (nothing after the final line). If the current branch is not opencode/abc123, switch to release/1.2 (git checkout release/1.2) since the tree is already verified clean and the branch is already verified free of unpushed commits; only finish with final line SABO_RESULT status=blocked reason=wrong-branch (nothing after the final line) if that checkout fails. Otherwise safe-attach without moving any branch (never -B): if on opencode/abc123 proceed; else if opencode/abc123 exists, check it out (git checkout opencode/abc123); else create it from release/1.2 (git checkout -b opencode/abc123 release/1.2) and record it (git config branch.opencode/abc123.opencodeBase release/1.2). Do not edit other files. Do not commit, push, merge, or tag; leave changes uncommitted. Reply with the absolute main checkout path on one line, then a final line exactly SABO_RESULT status=done branch=opencode/abc123 sha=<full 40-character HEAD SHA from git rev-parse HEAD>; nothing after the final line. On any refusal above, the final line is instead SABO_RESULT status=blocked reason=<single-token-no-spaces>; nothing after it."
# auto-derive (empty ref): never silently assume dev on a main repo.
case "$(maindir_prompt_of abc123 "")" in
  *"Derive BASE"*"refs/remotes/origin/HEAD"*"recorded base"*) check "maindir-prompt-auto-derives-base" "yes" "yes" ;;
  *) check "maindir-prompt-auto-derives-base" "$(maindir_prompt_of abc123 "")" "*Derive BASE*refs/remotes/origin/HEAD*recorded base*" ;;
esac
case "$(maindir_prompt_of abc123 "")" in
  *"from dev"|*"checkout -b opencode/abc123 dev"*) check "maindir-prompt-auto-not-dev" "assumes-dev" "no-dev-default" ;;
  *) check "maindir-prompt-auto-not-dev" "yes" "yes" ;;
esac
case "$(maindir_prompt_of abc123 "")" in
  *"Do not commit, push, merge, or tag"*) check "maindir-prompt-auto-no-commit-push" "yes" "yes" ;;
  *) check "maindir-prompt-auto-no-commit-push" "$(maindir_prompt_of abc123 "")" "*Do not commit, push, merge, or tag*" ;;
esac
check "maindir-prompt-exact-auto" \
  "$(maindir_prompt_of abc123 "")" \
  "In the main checkout: fetch origin (git fetch --prune). Derive BASE: refresh origin/HEAD (git remote set-head origin --auto); BASE is the origin/HEAD target (refs/remotes/origin/HEAD) with the refs/remotes/origin/ prefix stripped (short branch name, so git checkout BASE never detaches HEAD); if missing, use the ticket branch recorded base (git config branch.opencode/abc123.opencodeBase); if still missing, use dev if refs/remotes/origin/dev exists else main; verify refs/remotes/origin/BASE exists, else finish with final line SABO_RESULT status=blocked reason=no-base (nothing after the final line). If branch opencode/abc123 has a recorded base (git config branch.opencode/abc123.opencodeBase) that differs from BASE, do not edit anything and finish with final line SABO_RESULT status=blocked reason=wrong-base (nothing after the final line). Require a clean tree (git status --porcelain must be empty); if dirty, do not edit anything and finish with final line SABO_RESULT status=blocked reason=dirty (nothing after the final line). If branch opencode/abc123 has commits not on BASE (git log BASE..opencode/abc123 shows output), allow it only when refs/remotes/origin/opencode/abc123 exists, any recorded base (git config branch.opencode/abc123.opencodeBase) equals BASE, and all branch commits are already on origin (git rev-list --count origin/opencode/abc123..opencode/abc123 outputs 0) (clean re-run on the pushed branch: proceed to safe-attach below); otherwise do not edit anything and finish with final line SABO_RESULT status=blocked reason=branch-has-commits (nothing after the final line). If the current branch is not opencode/abc123, switch to BASE (git checkout BASE) since the tree is already verified clean and the branch is already verified free of unpushed commits; only finish with final line SABO_RESULT status=blocked reason=wrong-branch (nothing after the final line) if that checkout fails. Otherwise safe-attach without moving any branch (never -B): if on opencode/abc123 proceed; else if opencode/abc123 exists, check it out (git checkout opencode/abc123); else create it from BASE (git checkout -b opencode/abc123 BASE) and record BASE (git config branch.opencode/abc123.opencodeBase BASE). Do not edit other files. Do not commit, push, merge, or tag; leave changes uncommitted. Reply with the absolute main checkout path on one line, then a final line exactly SABO_RESULT status=done branch=opencode/abc123 sha=<full 40-character HEAD SHA from git rev-parse HEAD>; nothing after the final line. On any refusal above, the final line is instead SABO_RESULT status=blocked reason=<single-token-no-spaces>; nothing after it."
case "$(maindir_prompt_of abc123 "")" in
  *"status=blocked reason=wrong-base"*) check "maindir-prompt-auto-recorded-refusal" "yes" "yes" ;;
  *) check "maindir-prompt-auto-recorded-refusal" "$(maindir_prompt_of abc123 "")" "*status=blocked reason=wrong-base*" ;;
esac
if grep -q -- "--no-push" "${REMOTE_GREP_FILES[@]}" && grep -q "no_push=1" "${REMOTE_GREP_FILES[@]}"; then
  check "remote-no-push-flag-wired" "yes" "yes"
else
  check "remote-no-push-flag-wired" "no" "yes"
fi
case "$(maindir_prompt_of abc123 "")" in
  *"status=blocked"*"main checkout"*"branch"*) check "maindir-prompt-blocked-and-branch" "yes" "yes" ;;
  *) check "maindir-prompt-blocked-and-branch" "$(maindir_prompt_of abc123 "")" "*status=blocked*main checkout*branch*" ;;
esac
check "maindir-path-parse" \
  "$(printf 'created at /workspace/app-web-9 ok' | maindir_path_of_text)" \
  "/workspace/app-web-9"
check "maindir-path-takes-last" \
  "$(printf 'first /workspace/a then /workspace/b-2.' | maindir_path_of_text)" \
  "/workspace/b-2"
check "maindir-path-trailing-slash" \
  "$(printf 'at /workspace/a/ ok' | maindir_path_of_text)" \
  "/workspace/a"
check "maindir-path-ignores-non-workspace" \
  "$(printf 'cloned to /tmp/not-here.' | maindir_path_of_text)" \
  ""
check "maindir-verify-ok" \
  "$(maindir_verify_path "/workspace/app-web-9" "/workspace/app-web-9" && printf ok)" \
  "ok"
check "maindir-verify-trailing-slash" \
  "$(maindir_verify_path "/workspace/acme-1/" "/workspace/acme-1" && printf ok)" \
  "ok"
set +e
maindir_verify_path "/workspace/app-web-9" "/workspace/other-1" >/dev/null 2>&1; code=$?
set -e
check "maindir-verify-wrong-clone-rejected" "$code" "1"
set +e
maindir_verify_path "/workspace/app-web-9" "" >/dev/null 2>&1; code=$?
set -e
check "maindir-verify-missing-rejected" "$code" "64"

# CLI gates fail closed offline (before any network/password use).
set +e
out="$(env -u OPENCODE_RUNNER_PASSWORD OPENCODE_RUNNER_ENV=/nonexistent bash "$HERE/remote-opencode-exec.sh" run owner/repo --model opencode-go/minimax-m3.1-flash -- 'do it' 2>&1)"; code=$?
check "run-ticket-required" "$code" "64"
out="$(env -u OPENCODE_RUNNER_PASSWORD OPENCODE_RUNNER_ENV=/nonexistent bash "$HERE/remote-opencode-exec.sh" run owner/repo --worktree --ticket abc123 --model opencode-go/minimax-m3.1-flash -- 'do it' 2>&1)"; code=$?
check "run-worktree-removed" "$code" "64"
out="$(env -u OPENCODE_RUNNER_PASSWORD OPENCODE_RUNNER_ENV=/nonexistent bash "$HERE/remote-opencode-exec.sh" worktree owner/repo --ticket abc123 --model opencode-go/minimax-m3.1-flash 2>&1)"; code=$?
check "worktree-command-removed" "$code" "64"
out="$(env -u OPENCODE_RUNNER_PASSWORD OPENCODE_RUNNER_ENV=/nonexistent bash "$HERE/remote-opencode-exec.sh" run owner/repo --ticket abc123 2>&1)"; code=$?
set -e
check "run-model-required" "$code" "64"
set +e
out="$(env -u OPENCODE_RUNNER_PASSWORD OPENCODE_RUNNER_ENV=/nonexistent bash "$HERE/remote-opencode-exec.sh" run owner/repo --ticket abc123 --model opencode-go/minimax-m3.1-flash -- 'do it' 2>&1)"; code=$?
set -e
check "run-ticket-model-pass-gate" "$code" "2"  # 2 = password missing, gate passed

# review-handoff accepts a main checkout dir and prints the working diff for it.
set +e
tmp_out="$(mktemp)"
(
  load_password() { return 0; }
  api_get() { cat "$FIX/review-handoff.json"; }
  fetch_diff() { printf 'dir=%s\n' "$1"; cat "$FIX/review-handoff.diff"; }
  cmd_review_handoff "sess-99" "/workspace/acme-app-999" >"$tmp_out" 2>&1
); code=$?
set -e
check "handoff-maindir-exit-zero" "$code" "0"
case "$(cat "$tmp_out")" in
  *"dir=/workspace/acme-app-999"*) check "handoff-maindir-diff-dir" "yes" "yes" ;;
  *) check "handoff-maindir-diff-dir" "$(cat "$tmp_out")" "*main checkout dir*" ;;
esac
rm -f "$tmp_out"

# 32. PR #32 review findings, main-dir edition: ticket/ref allowlist, exact
# path reply with verification, mandatory prep on every run.
# Ticket allowlist [A-Za-z0-9._-], start alphanumeric.
check "maindir-ticket-dots-dashes" \
  "$(maindir_branch_of "a.b-c_d9")" \
  "opencode/a.b-c_d9"
for bad_t in 'bad;ticket' 'bad&ticket' 'bad`ticket' 'bad$ticket' '-abc' '.abc' 'a/b' 'a..b' 'a b' 'a//b'; do
  set +e
  maindir_branch_of "$bad_t" >/dev/null 2>&1; code=$?
  set -e
  check "maindir-ticket-rejected-$bad_t" "$code" "64"
done
set +e
printf 'bad\nticket' | { maindir_branch_of "$(cat)" >/dev/null 2>&1; }; code=$?
set -e
check "maindir-ticket-rejected-newline" "$code" "64"
# Ref allowlist [A-Za-z0-9._/-], start alphanumeric; rejects ; & newline.
check "maindir-ref-slash-ok" \
  "$(maindir_ref_of "feature/x-1.2")" \
  "feature/x-1.2"
for bad_r in 'bad;ref' 'bad&ref' 'a b' '-x' 'a..b' 'a//b'; do
  set +e
  maindir_ref_check "$bad_r" >/dev/null 2>&1; code=$?
  set -e
  check "maindir-ref-rejected-$bad_r" "$code" "64"
done
set +e
printf 'a\nb' | { maindir_ref_check "$(cat)" >/dev/null 2>&1; }; code=$?
set -e
check "maindir-ref-rejected-newline" "$code" "64"
set +e
maindir_prompt_of 'bad;ticket' "" >/dev/null 2>&1; code=$?
set -e
check "maindir-prompt-bad-ticket-rejected" "$code" "64"
set +e
maindir_prompt_of abc123 'bad;ref' >/dev/null 2>&1; code=$?
set -e
check "maindir-prompt-bad-ref-rejected" "$code" "64"
set +e
out="$(env -u OPENCODE_RUNNER_PASSWORD OPENCODE_RUNNER_ENV=/nonexistent bash "$HERE/remote-opencode-exec.sh" run owner/repo --ticket 'bad;ticket' --model opencode-go/minimax-m3.1-flash -- 'do it' 2>&1)"; code=$?
check "run-cli-bad-ticket-rejected" "$code" "64"
out="$(env -u OPENCODE_RUNNER_PASSWORD OPENCODE_RUNNER_ENV=/nonexistent bash "$HERE/remote-opencode-exec.sh" run owner/repo dev --ticket abc123 --model opencode-go/minimax-m3.1-flash -- 'do it' 2>&1)"; code=$?
set -e
check "run-cli-ref-passes-gate" "$code" "2"  # 2 = password missing, gate passed
# Branch reply: parse newest token, verify equals opencode/<ticket>.
check "maindir-branch-parse" \
  "$(printf 'path /workspace/a\nbranch opencode/abc123' | maindir_branch_of_text)" \
  "opencode/abc123"
check "maindir-branch-takes-last" \
  "$(printf 'branch opencode/old1 then branch opencode/abc123.' | maindir_branch_of_text)" \
  "opencode/abc123"
check "maindir-verify-branch-ok" \
  "$(maindir_verify_branch abc123 opencode/abc123 && printf ok)" \
  "ok"
set +e
maindir_verify_branch abc123 opencode/other >/dev/null 2>&1; code=$?
set -e
check "maindir-verify-branch-mismatch-rejected" "$code" "1"
set +e
maindir_verify_branch abc123 "" >/dev/null 2>&1; code=$?
set -e
check "maindir-verify-branch-missing-rejected" "$code" "64"
# Prep aborts on BLOCKED dirty reply (no edits, exit 2 so callers log blocked).
set +e
(
  create_session() { printf 'sess-blocked-1'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { return 0; }
  wait_session() { return 0; }
  api_get() { printf 'dirty tree seen\nSABO_RESULT status=blocked reason=dirty'; }
  last_assistant_text() { cat; }
  do_prepare_maindir "/workspace/acme-1" "t1" "" "opencode-go/minimax-m3.1-flash" "" >/dev/null 2>&1
); code=$?
set -e
check "prep-blocked-dirty-aborts" "$code" "2"
# Prep aborts on BLOCKED wrong-branch reply with exit 2 (cmd_run logs blocked).
set +e
(
  create_session() { printf 'sess-blocked-2'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { return 0; }
  wait_session() { return 0; }
  api_get() { printf 'SABO_RESULT status=blocked reason=wrong-branch'; }
  last_assistant_text() { cat; }
  do_prepare_maindir "/workspace/acme-1" "t1" "" "opencode-go/minimax-m3.1-flash" "" >/dev/null 2>&1
); code=$?
set -e
check "prep-blocked-wrong-branch-exit-2" "$code" "2"
case "$(maindir_prompt_of abc123 "")" in
  *"status=blocked reason=wrong-branch"*) check "maindir-prompt-wrong-branch" "yes" "yes" ;;
  *) check "maindir-prompt-wrong-branch" "$(maindir_prompt_of abc123 "")" "*status=blocked reason=wrong-branch*" ;;
esac
case "$(maindir_prompt_of abc123 "")" in
  *"switch to BASE (git checkout BASE)"*) check "maindir-prompt-checkout-base-auto" "yes" "yes" ;;
  *) check "maindir-prompt-checkout-base-auto" "$(maindir_prompt_of abc123 "")" "*switch to BASE (git checkout BASE)*" ;;
esac
case "$(maindir_prompt_of abc123 "release/1.2")" in
  *"switch to release/1.2 (git checkout release/1.2)"*) check "maindir-prompt-checkout-base-ref" "yes" "yes" ;;
  *) check "maindir-prompt-checkout-base-ref" "$(maindir_prompt_of abc123 "release/1.2")" "*switch to release/1.2 (git checkout release/1.2)*" ;;
esac
set +e
tmp_prep_blocked_state="$(mktemp -d)"
(
  export OPENCODE_EXEC_STATE="$tmp_prep_blocked_state"
  acquire_repo_lock() { return 0; }
  load_password() { return 0; }
  do_fetch_repo() { printf 'sess-fetch-9 /workspace/owner_repo-9'; return 0; }
  do_prepare_maindir() { echo "remote-opencode-exec: maindir: remote reports BLOCKED, no edits made (session sess-prep-9)" >&2; return 2; }
  cmd_run "owner/repo" --ticket t1 --model opencode-go/minimax-m3.1-flash -- 'do it' >/dev/null 2>&1
); code=$?
set -e
check "prep-blocked-cmd-run-exit-2" "$code" "2"
check "prep-blocked-cmd-run-logs-blocked" "$(cut -f9 "$tmp_prep_blocked_state/dispatch-log.tsv" | tail -n 1)" "blocked"
rm -rf "$tmp_prep_blocked_state"
# Prep verifies path AND branch: wrong path aborts, right pair prints sid+dir.
set +e
(
  create_session() { printf 'sess-br-1'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { return 0; }
  wait_session() { return 0; }
  api_get() { printf 'x'; }
  last_assistant_text() { printf 'at /workspace/acme-1\nSABO_RESULT status=done branch=opencode/wrong sha=abcdef0123456789abcdef0123456789abcdef01'; }
  do_prepare_maindir "/workspace/acme-1" "t1" "" "opencode-go/minimax-m3.1-flash" "" >/dev/null 2>&1
); code=$?
set -e
check "prep-wrong-branch-aborts" "$code" "1"
check "prep-right-branch-prints-sid-path" \
  "$(create_session() { printf 'sess-br-2'; }; set_session_model() { return 0; }; set_session_agent() { return 0; }; send_prompt() { return 0; }; wait_session() { return 0; }; api_get() { printf 'x'; }; last_assistant_text() { printf 'BLOCKED was avoided, at /workspace/acme-1\nSABO_RESULT status=done branch=opencode/t1 sha=abcdef0123456789abcdef0123456789abcdef01'; }; do_prepare_maindir "/workspace/acme-1" "t1" "" "opencode-go/minimax-m3.1-flash" "")" \
  "sess-br-2 /workspace/acme-1"
# run with stubbed API: header carries the ticket, the prompt carries the
# no-commit rule, and prep runs before the build session.
set +e
run_wt_state="$(mktemp -d)"
(
  export RUN_WT_STATE="$run_wt_state"
  acquire_repo_lock() { return 0; }
  load_password() { return 0; }
  need_cmd() { return 0; }
  log_dispatch() { return 0; }
  write_last_run() { return 0; }
  do_fetch_repo() { printf 'fetch %s %s' "$1" "$2" >>"$RUN_WT_STATE/order"; printf 'fetch-sid-9 /workspace/owner_repo-9'; }
  do_prepare_maindir() { printf 'prep %s %s' "$2" "$3" >>"$RUN_WT_STATE/order"; printf 'prep-sid-9 /workspace/owner_repo-9'; }
  create_session() { printf 'build %s' "$1" >>"$RUN_WT_STATE/order"; printf 'build-sid-9'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { printf '%s' "$2" >"$RUN_WT_STATE/prompt.txt"; }
  wait_session() { return 0; }
  api_get() { printf '{}'; }
  last_assistant_text() { printf 'work done'; }
  fetch_diff() { printf ''; }
  lane_allows_push() { return 1; } # force legacy no-push path for this prep-order test
  cmd_run "owner/repo" --ticket t1 --model opencode-go/minimax-m3.1-flash -- "do the thing" >/dev/null 2>&1
); code=$?
set -e
check "run-maindir-stubbed-exit-zero" "$code" "0"
check "run-maindir-prep-before-build" \
  "$(cat "$run_wt_state/order")" \
  "fetch owner/repo prep t1 build /workspace/owner_repo-9"
case "$(cat "$run_wt_state/prompt.txt")" in
  *"ticket=t1"*) check "run-maindir-header-carries-ticket" "yes" "yes" ;;
  *) check "run-maindir-header-carries-ticket" "$(cat "$run_wt_state/prompt.txt")" "*ticket=t1*" ;;
esac
case "$(cat "$run_wt_state/prompt.txt")" in
  *"Do not stage, commit, or push; leave changes uncommitted"*) check "run-maindir-no-commit-suffix" "yes" "yes" ;;
  *) check "run-maindir-no-commit-suffix" "$(cat "$run_wt_state/prompt.txt")" "*no-commit*" ;;
esac
rm -rf "$run_wt_state"

# 33. Main-dir prep accepts the exact clone path only.
case "$(maindir_prompt_of abc123 "")" in
  *"absolute main checkout path"*) check "maindir-prompt-asks-absolute" "yes" "yes" ;;
  *) check "maindir-prompt-asks-absolute" "$(maindir_prompt_of abc123 "")" "*absolute main checkout path*" ;;
esac
check "maindir-path-subpath-accepted-verbatim" \
  "$(printf 'see /workspace/a/sub/dir done' | maindir_path_of_text)" \
  "/workspace/a/sub/dir"
set +e
maindir_verify_path "/workspace/acme-1" "/workspace/acme-1/sub" >/dev/null 2>&1; code=$?
set -e
check "maindir-verify-subpath-rejected" "$code" "1"
# do_prepare_maindir end-to-end with stubbed network.
set +e
(
  create_session() { printf 'sess-rel-1'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { return 0; }
  wait_session() { return 0; }
  api_get() { printf 'x'; }
  last_assistant_text() { printf 'done at /workspace/acme-1\nSABO_RESULT status=done branch=opencode/t1 sha=abcdef0123456789abcdef0123456789abcdef01'; }
  do_prepare_maindir "/workspace/acme-1" "t1" "" "opencode-go/minimax-m3.1-flash" "" 2>/dev/null
); code=$?
set -e
check "prep-exact-path-ok" "$code" "0"
set +e
(
  create_session() { printf 'sess-rel-2'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { return 0; }
  wait_session() { return 0; }
  api_get() { printf 'x'; }
  last_assistant_text() { printf 'done at /workspace/acme-1/\nSABO_RESULT status=done branch=opencode/t1 sha=abcdef0123456789abcdef0123456789abcdef01'; }
  out="$(do_prepare_maindir "/workspace/acme-1" "t1" "" "opencode-go/minimax-m3.1-flash" "" 2>/dev/null)"
  code=$?
  [ "$code" -eq 0 ] && [ "$out" = "sess-rel-2 /workspace/acme-1" ]
); code=$?
set -e
check "prep-trailing-slash-normalized" "$code" "0"
set +e
(
  create_session() { printf 'sess-rel-3'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { return 0; }
  wait_session() { return 0; }
  api_get() { printf 'x'; }
  last_assistant_text() { printf 'at /workspace/other-9\nSABO_RESULT status=done branch=opencode/t1 sha=abcdef0123456789abcdef0123456789abcdef01'; }
  do_prepare_maindir "/workspace/acme-1" "t1" "" "opencode-go/minimax-m3.1-flash" "" >/dev/null 2>&1
); code=$?
set -e
check "prep-wrong-clone-rejected" "$code" "1"


# 35. Commit+push delivery (owner decision 2026-11-30): build runs push the
# ticket branch and open the dev PR; audits/architect never push; --no-push
# suppresses; production base refused; head-unchanged skips PR.
check "push-summary-first-line" \
  "$(push_summary_of "$(printf 'second line\n\nfirst thought\n')" "")" \
  "second line"
check "push-summary-trims-and-caps" \
  "$(push_summary_of "  padded summary  " "")" \
  "padded summary"
check "push-summary-falls-back-to-ticket" \
  "$(push_summary_of "" "t9")" \
  "t9"
check "push-summary-sanitizes" \
  "$(push_summary_of 'fix "x" `y`' "")" \
  "fix x y"
check "push-title-format" \
  "$(push_title_of build t1 "fix login")" \
  "build(t1): fix login"
check "finish-prompt-exact" \
  "$(finish_prompt_of t1 build)" \
  'On branch opencode/t1: leave all changes uncommitted. Do not stage, commit, or push anything; the wrapper stages, credential-scans, commits, and pushes itself after your reply, so never run any git staging, committing, or pushing commands. If git status --porcelain is empty, do nothing and finish with final line SABO_RESULT status=blocked reason=no-changes (nothing after the final line). Check the current branch (git branch --show-current): if it is not opencode/t1, or is dev, main, or production, finish with final line SABO_RESULT status=blocked reason=wrong-branch (nothing after the final line). Otherwise finish with final line exactly SABO_RESULT status=done branch=opencode/t1; nothing after the final line. The sha field is optional and ignored if present; do not create any commit to manufacture one. Do not merge, do not tag, never use base production. On refusal the final line is instead SABO_RESULT status=blocked reason=<single-token-no-spaces> as specified above; nothing after it.'
# G7 grep proof: no prompt instructs the model to stage/commit/push
# (no git add / git commit / git push command text in any model prompt).
_g7_prompts="$(finish_prompt_of t1 build)
$(remote_task_prompt_of build build opencode-go/muse-spark-1.3-contributor high t1 build "do it")
$(maindir_prompt_of t1 "")"
case "$_g7_prompts" in
  *"git add"*|*"git commit"*|*"git push"*) check "g7-prompts-no-model-git-commit-commands" "found" "absent" ;;
  *) check "g7-prompts-no-model-git-commit-commands" "absent" "absent" ;;
esac
case "$(finish_prompt_of t1 build)" in
  *"--force"*) check "finish-prompt-no-force" "found" "absent" ;;
  *) check "finish-prompt-no-force" "absent" "absent" ;;
esac
case "$(finish_prompt_of t1 build)" in
  *"origin HEAD"*) check "finish-prompt-never-head" "uses-HEAD" "no-HEAD" ;;
  *) check "finish-prompt-never-head" "yes" "yes" ;;
esac
push_refuse_prompt="$(finish_prompt_of t1 build)"
case "$push_refuse_prompt" in
  *dev*main*production*) has_branches=yes ;; *) has_branches=no ;;
esac
case "$push_refuse_prompt" in
  *reason=no-changes*) has_nochanges=yes ;; *) has_nochanges=no ;;
esac
check "push-prompt-refuses-branches-and-empty" "$has_branches+$has_nochanges" "yes+yes"
set +e
finish_prompt_of t1 audits >/dev/null 2>&1; code=$?
set -e
check "push-prompt-non-build-lane-rejected" "$code" "64"
lane_allows_push build; code=$?
check "push-allowed-build" "$code" "0"
set +e
lane_allows_push build-fallback; code=$?
set -e
check "push-allowed-build-fallback" "$code" "0"
set +e
lane_allows_push audits >/dev/null 2>&1; code=$?
set -e
check "push-denied-audits" "$code" "1"
set +e
lane_allows_push architect >/dev/null 2>&1; code=$?
set -e
check "push-denied-architect" "$code" "1"
set +e
pr_base_check dev >/dev/null 2>&1; code=$?
set -e
check "pr-base-dev-allowed" "$code" "0"
set +e
pr_base_check production >/dev/null 2>&1; code=$?
set -e
check "pr-base-production-refused" "$code" "64"
# G7: classify_push_reply is gone; status comes from the marker parse
# only (parse_final_result), sha optional (and ignored at the push site).
if declare -F classify_push_reply >/dev/null 2>&1; then _cls=present; else _cls=absent; fi
check "push-classify-removed" "$_cls" "absent"
check "marker-done-with-sha" \
  "$(parse_final_result "$(printf 'pushed it\nSABO_RESULT status=done branch=opencode/t1 sha=abcdef0123456789abcdef0123456789abcdef01')")" \
  "status=done branch=opencode/t1 sha=abcdef0123456789abcdef0123456789abcdef01"
check "marker-done-without-sha" \
  "$(parse_final_result "$(printf 'work done\nSABO_RESULT status=done branch=opencode/t1')")" \
  "status=done branch=opencode/t1"
set +e
parse_final_result "refusing to push opencode/t1 abcdef0123456789abcdef0123456789abcdef01" >/dev/null 2>&1; code=$?
set -e
check "marker-refusal-prose-rejected" "$code" "1"
set +e
parse_final_result "SABO_RESULT status=done branch=opencode/t1 sha=abcdef0" >/dev/null 2>&1; code=$?
set -e
check "marker-short-sha-rejected" "$code" "1"
check "marker-no-changes" \
  "$(parse_final_result "SABO_RESULT status=blocked reason=no-changes")" \
  "status=blocked reason=no-changes"
check "marker-blocked" \
  "$(parse_final_result "SABO_RESULT status=blocked reason=wrong-branch")" \
  "status=blocked reason=wrong-branch"
set +e
parse_final_result "BLOCKED wrong branch, the old prose token" >/dev/null 2>&1; code=$?
set -e
check "marker-prose-blocked-word-ignored" "$code" "1"
set +e
parse_final_result "all done, nothing here" >/dev/null 2>&1; code=$?
set -e
check "marker-unknown-no-branch" "$code" "1"
# --no-push is accepted at the gate stage (exit 2 = password missing).
set +e
out="$(env -u OPENCODE_RUNNER_PASSWORD OPENCODE_RUNNER_ENV=/nonexistent bash "$HERE/remote-opencode-exec.sh" run owner/repo --ticket t1 --no-push --model opencode-go/minimax-m3.1-flash -- "do it" 2>&1)"; code=$?
set -e
check "run-no-push-flag-accepted" "$code" "2"
# --no-push suppresses the push session (stubbed run: build prompt only).
set +e
run_nopush_state="$(mktemp -d)"
(
  export RUN_WT_STATE="$run_nopush_state"
  acquire_repo_lock() { return 0; }
  load_password() { return 0; }
  need_cmd() { return 0; }
  log_dispatch() { return 0; }
  write_last_run() { return 0; }
  do_fetch_repo() { printf 'fetch-sid-9 /workspace/owner_repo-9'; }
  do_prepare_maindir() { printf 'prep-sid-9 /workspace/owner_repo-9'; }
  create_session() { printf 'build-sid-9'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { printf '%s' "$2" >>"$RUN_WT_STATE/prompts.txt"; }
  wait_session() { return 0; }
  api_get() { printf '{}'; }
  last_assistant_text() { printf 'work done'; }
  fetch_diff() { printf ''; }
  do_push_commit() { printf 'PUSH-SHOULD-NOT-HAPPEN' >>"$RUN_WT_STATE/push-probe"; printf 'no changes'; return 0; }
  cmd_run "owner/repo" --ticket t1 --no-push --model opencode-go/minimax-m3.1-flash -- "do the thing" >/dev/null 2>&1
); code=$?
set -e
check "run-no-push-exit-zero" "$code" "0"
if [ -f "$run_nopush_state/push-probe" ]; then
  check "run-no-push-suppresses-push" "pushed" "suppressed"
else
  check "run-no-push-suppresses-push" "suppressed" "suppressed"
fi
rm -rf "$run_nopush_state"
# fetch_diff failure (audit-p0 final review F5): run diff is
# best-effort-with-warning by default (warns naming session+dir,
# proceeds, exit 0); --no-push fails nonzero (diff is the deliverable).
_diff_setup() {
  acquire_repo_lock() { return 0; }
  load_password() { return 0; }
  need_cmd() { return 0; }
  log_dispatch() { return 0; }
  write_last_run() { return 0; }
  do_fetch_repo() { printf 'fetch-sid-9 /workspace/owner_repo-9'; }
  do_prepare_maindir() { printf 'prep-sid-9 /workspace/owner_repo-9'; }
  create_session() { printf 'build-sid-9'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { return 0; }
  wait_session() { return 0; }
  api_get() { printf '{}'; }
  last_assistant_text() { printf 'work done'; }
  fetch_diff() { return 7; }
  do_push_commit() { printf 'PUSH-SHOULD-NOT-HAPPEN' >>"$RUN_WT_STATE/push-probe"; printf 'no changes'; return 0; }
}
set +e
run_diff_state="$(mktemp -d)"
(
  export RUN_WT_STATE="$run_diff_state"
  _diff_setup
  cmd_run "owner/repo" --lane audits --ticket t1 --model opencode-go/minimax-m3.1-flash -- "do the thing" >"$RUN_WT_STATE/out.txt" 2>&1
); code=$?
set -e
check "run-diff-fail-default-exit-zero" "$code" "0"
case "$(cat "$run_diff_state/out.txt" 2>/dev/null)" in
  *"WARN: diff unavailable"*"build-sid-9"*"/workspace/owner_repo-9"*) check "run-diff-fail-default-warn" "yes" "yes" ;;
  *) check "run-diff-fail-default-warn" "$(cat "$run_diff_state/out.txt" 2>/dev/null)" "*WARN diff unavailable session+dir*" ;;
esac
rm -rf "$run_diff_state"
set +e
run_diff_state="$(mktemp -d)"
(
  export RUN_WT_STATE="$run_diff_state"
  _diff_setup
  cmd_run "owner/repo" --ticket t1 --no-push --model opencode-go/minimax-m3.1-flash -- "do the thing" >"$RUN_WT_STATE/out.txt" 2>&1
); code=$?
set -e
check "run-diff-fail-no-push-nonzero" "$code" "1"
case "$(cat "$run_diff_state/out.txt" 2>/dev/null)" in
  *"WARN: diff unavailable"*"build-sid-9"*) check "run-diff-fail-no-push-warn" "yes" "yes" ;;
  *) check "run-diff-fail-no-push-warn" "$(cat "$run_diff_state/out.txt" 2>/dev/null)" "*WARN diff unavailable*" ;;
esac
if [ -f "$run_diff_state/push-probe" ]; then
  check "run-diff-fail-no-push-no-push-session" "pushed" "suppressed"
else
  check "run-diff-fail-no-push-no-push-session" "suppressed" "suppressed"
fi
rm -rf "$run_diff_state"
unset -f _diff_setup
# --task-class + architect reason thread end-to-end (audit3 #1): prompt
# header, dispatch-log task_class/reason columns, and last-run all carry them.
set +e
run_tc_state="$(mktemp -d)"
(
  export RUN_WT_STATE="$run_tc_state"
  acquire_repo_lock() { return 0; }
  load_password() { return 0; }
  need_cmd() { return 0; }
  log_dispatch() { printf '%s' "$6" >"$RUN_WT_STATE/tc.txt"; printf '%s' "$7" >"$RUN_WT_STATE/reason.txt"; }
  write_last_run() { printf '%s' "$8" >"$RUN_WT_STATE/lr.txt"; }
  do_fetch_repo() { printf 'fetch-sid-9 /workspace/owner_repo-9'; }
  do_prepare_maindir() { printf 'prep-sid-9 /workspace/owner_repo-9'; }
  create_session() { printf 'arch-sid-9'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { printf '%s' "$2" >>"$RUN_WT_STATE/prompts.txt"; }
  wait_session() { return 0; }
  api_get() { printf '{}'; }
  last_assistant_text() { printf 'findings'; }
  fetch_diff() { printf ''; }
  cmd_run "owner/repo" --lane architect --task-class architecture --architect-reason "blocker build cannot solve" --ticket t1 --no-push --model opencode-go/kimi-k3.2-flash -- "investigate" >/dev/null 2>&1
); code=$?
set -e
check "run-task-class-exit-zero" "$code" "0"
check "run-task-class-logged" "$(cat "$run_tc_state/tc.txt" 2>/dev/null)" "architecture"
check "run-task-class-reason-logged" "$(cat "$run_tc_state/reason.txt" 2>/dev/null)" "blocker build cannot solve"
check "run-task-class-last-run" "$(cat "$run_tc_state/lr.txt" 2>/dev/null)" "architecture"
case "$(cat "$run_tc_state/prompts.txt" 2>/dev/null)" in
  *"task-class=architecture"*) check "run-task-class-in-prompt" "yes" "yes" ;;
  *) check "run-task-class-in-prompt" "$(cat "$run_tc_state/prompts.txt" 2>/dev/null)" "*task-class=architecture*" ;;
esac
rm -rf "$run_tc_state"
# Build run passes push intent: stubbed push session sees the push prompt.
set +e
run_push_state="$(mktemp -d)"
(
  export RUN_WT_STATE="$run_push_state"
  acquire_repo_lock() { return 0; }
  load_password() { return 0; }
  need_cmd() { return 0; }
  log_dispatch() { printf '%s' "$7" >"$RUN_WT_STATE/reason.txt"; }
  write_last_run() { return 0; }
  do_fetch_repo() { printf 'fetch-sid-9 /workspace/owner_repo-9'; }
  do_prepare_maindir() { printf 'prep-sid-9 /workspace/owner_repo-9'; }
  create_session() { printf 'sess-%s' "$1" | tr '/' '_'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { printf '%s\n---PROMPT---\n' "$2" >>"$RUN_WT_STATE/prompts.txt"; }
  wait_session() { return 0; }
  api_get() { printf '{}'; }
  last_assistant_text() {
    if grep -q "leave all changes uncommitted" "$RUN_WT_STATE/prompts.txt" 2>/dev/null; then
      printf 'BLOCKED was avoided, work left uncommitted\nSABO_RESULT status=done branch=opencode/t1'
    else
      printf 'did the work'
    fi
  }
  fetch_diff() { printf ''; }
  scripted_remote_push() { printf 'abcdef0123456789abcdef0123456789abcdef01'; return 0; }
  remote_sha_of() { printf 'abcdef0123456789abcdef0123456789abcdef01'; }
  pr_url_for_head() { printf ''; }
  # stub the real pr-create script via SCRIPT_DIR shim
  mkdir -p "$RUN_WT_STATE/bin"
  printf '#!/usr/bin/env bash\nprintf "https://github.com/owner/repo/pull/999"\n' >"$RUN_WT_STATE/bin/pr-create.sh"
  chmod +x "$RUN_WT_STATE/bin/pr-create.sh"
  SCRIPT_DIR="$RUN_WT_STATE/bin" cmd_run "owner/repo" --ticket t1 --model opencode-go/minimax-m3.1-flash -- "do the thing" >"$RUN_WT_STATE/out.txt" 2>&1
); code=$?
set -e
check "run-build-push-exit-zero" "$code" "0"
# G7: no model prompt carries a git push/commit instruction.
case "$(cat "$run_push_state/prompts.txt" 2>/dev/null)" in
  *"git push"*|*"git add"*|*"git commit"*) check "run-build-no-model-commit-in-prompt" "found" "absent" ;;
  *) check "run-build-no-model-commit-in-prompt" "absent" "absent" ;;
esac
case "$(cat "$run_push_state/prompts.txt" 2>/dev/null)" in
  *"leave all changes uncommitted"*) check "run-build-finish-intent-in-prompt" "yes" "yes" ;;
  *) check "run-build-finish-intent-in-prompt" "$(cat "$run_push_state/prompts.txt" 2>/dev/null)" "*finish intent*" ;;
esac
case "$(cat "$run_push_state/prompts.txt" 2>/dev/null)" in
  *"origin HEAD"*) check "run-build-push-never-head" "uses-HEAD" "no-HEAD" ;;
  *) check "run-build-push-never-head" "yes" "yes" ;;
esac
case "$(cat "$run_push_state/out.txt" 2>/dev/null)" in
  *"abcdef0123456789abcdef0123456789abcdef01"*pull/999*) check "run-build-reports-sha-and-pr" "yes" "yes" ;;
  *) check "run-build-reports-sha-and-pr" "$(cat "$run_push_state/out.txt" 2>/dev/null)" "*sha*pr*" ;;
esac
case "$(cat "$run_push_state/reason.txt" 2>/dev/null)" in
  *abcdef0123456789abcdef0123456789abcdef01*pull/999*) check "run-build-logs-sha-and-pr" "yes" "yes" ;;
  *) check "run-build-logs-sha-and-pr" "$(cat "$run_push_state/reason.txt" 2>/dev/null)" "*sha*pr*" ;;
esac
rm -rf "$run_push_state"
# Head unchanged: "no changes" push reply skips PR creation.
set +e
run_nc_state="$(mktemp -d)"
(
  export RUN_WT_STATE="$run_nc_state"
  acquire_repo_lock() { return 0; }
  load_password() { return 0; }
  need_cmd() { return 0; }
  log_dispatch() { printf '%s' "$7" >"$RUN_WT_STATE/reason.txt"; }
  write_last_run() { return 0; }
  do_fetch_repo() { printf 'fetch-sid-9 /workspace/owner_repo-9'; }
  do_prepare_maindir() { printf 'prep-sid-9 /workspace/owner_repo-9'; }
  create_session() { printf 'sess-1'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { return 0; }
  wait_session() { return 0; }
  api_get() { printf '{}'; }
  last_assistant_text() { printf 'work done'; }
  fetch_diff() { printf ''; }
  do_push_commit() { printf 'SABO_RESULT status=blocked reason=no-changes'; }
  pr_url_for_head() { printf 'SHOULD-NOT-CHECK'; return 0; }
  cmd_run "owner/repo" --ticket t1 --model opencode-go/minimax-m3.1-flash -- "do the thing" >"$RUN_WT_STATE/out.txt" 2>&1
); code=$?
set -e
check "run-no-changes-exit-zero" "$code" "0"
case "$(cat "$run_nc_state/out.txt")" in
  *"no changes"*) check "run-no-changes-reports-skip" "yes" "yes" ;;
  *) check "run-no-changes-reports-skip" "$(cat "$run_nc_state/out.txt")" "*no changes*" ;;
esac
check "run-no-changes-logs-reason" "$(cat "$run_nc_state/reason.txt")" "no-changes"
rm -rf "$run_nc_state"
# Push verification failure prints BLOCKED push and exits nonzero.
set +e
(
  acquire_repo_lock() { return 0; }
  load_password() { return 0; }
  need_cmd() { return 0; }
  log_dispatch() { return 0; }
  write_last_run() { return 0; }
  do_fetch_repo() { printf 'fetch-sid-9 /workspace/owner_repo-9'; }
  do_prepare_maindir() { printf 'prep-sid-9 /workspace/owner_repo-9'; }
  create_session() { printf 'sess-1'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { return 0; }
  wait_session() { return 0; }
  api_get() { printf '{}'; }
  last_assistant_text() { printf 'work done'; }
  fetch_diff() { printf ''; }
  do_push_commit() { printf 'SABO_RESULT status=blocked reason=secret'; }
  out_tmp="$(mktemp)"
  cmd_run "owner/repo" --ticket t1 --model opencode-go/minimax-m3.1-flash -- "do the thing" >"$out_tmp" 2>&1
  code=$?
  out="$(cat "$out_tmp")"
  rm -f "$out_tmp"
  case "$out" in
    *"BLOCKED push"*) check "run-push-failed-blocked-message" "yes" "yes" ;;
    *) check "run-push-failed-blocked-message" "$out" "*BLOCKED push*" ;;
  esac
  check "run-push-failed-nonzero" "$code" "1"
); set -e

# Round 2: remote-verified push, dev-only PR reuse, wrapper branch
# enforcement, re-run-safe prep.
check "marker-done-then-no-changes-prose" \
  "$(parse_final_result "$(printf 'no changes was considered earlier\nSABO_RESULT status=done branch=opencode/t1 sha=abcdef0123456789abcdef0123456789abcdef01')")" \
  "status=done branch=opencode/t1 sha=abcdef0123456789abcdef0123456789abcdef01"
check "marker-wins-over-prose-blocked" \
  "$(parse_final_result "$(printf 'BLOCKED was avoided; branch opencode/t1 pushed\nSABO_RESULT status=done branch=opencode/t1')")" \
  "status=done branch=opencode/t1"
check "marker-exact-no-changes-trimmed" \
  "$(parse_final_result "$(printf 'tidy tree\nSABO_RESULT status=blocked reason=no-changes')")" \
  "status=blocked reason=no-changes"
set +e
parse_final_result "no changes." >/dev/null 2>&1; code=$?
set -e
check "marker-no-changes-period-not-exact" "$code" "1"
# Remote SHA verification: match passes, mismatch/empty fails.
check "verify-push-sha-match" \
  "$(remote_sha_of() { printf 'abcdef0123456789abcdef0123456789abcdef01'; }; verify_push_sha owner/repo opencode/t1 abcdef0123456789abcdef0123456789abcdef01 && printf ok)" \
  "ok"
set +e
( remote_sha_of() { printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef'; }; verify_push_sha owner/repo opencode/t1 abcdef0123456789abcdef0123456789abcdef01 >/dev/null 2>&1 ); code=$?
set -e
check "verify-push-sha-mismatch-rejected" "$code" "1"
set +e
( remote_sha_of() { printf 'abcdef0123456789abcdef0123456789abcdef01'; }; verify_push_sha owner/repo opencode/t1 abcdef0 >/dev/null 2>&1 ); code=$?
set -e
check "verify-short-sha-rejected" "$code" "1"
set +e
( remote_sha_of() { printf ''; }; verify_push_sha owner/repo opencode/t1 abcdef0123456789abcdef0123456789abcdef01 >/dev/null 2>&1 ); code=$?
set -e
check "verify-push-sha-empty-rejected" "$code" "1"
# remote_sha_of hits the git ref API path (stubbed gh-agent).
tmp_ref_state="$(mktemp -d)"
mkdir -p "$tmp_ref_state/bin"
printf '#!/usr/bin/env bash\nprintf "%%s" "$*" >"%s/args.txt"\nprintf "abc123"\n' "$tmp_ref_state" >"$tmp_ref_state/bin/gh-agent.sh"
chmod +x "$tmp_ref_state/bin/gh-agent.sh"
check "remote-sha-api-shape" \
  "$(SCRIPT_DIR="$tmp_ref_state/bin" remote_sha_of "owner/repo" "opencode/t1")" \
  "abc123"
case "$(cat "$tmp_ref_state/args.txt")" in
  *"repos/owner/repo/git/ref/heads/opencode/t1"*) check "remote-sha-api-path" "yes" "yes" ;;
  *) check "remote-sha-api-path" "$(cat "$tmp_ref_state/args.txt")" "*repos/owner/repo/git/ref/heads/opencode/t1*" ;;
esac
rm -rf "$tmp_ref_state"
# Rejected push: reported SHA differs from the remote ref -> BLOCKED, nonzero.
set +e
(
  acquire_repo_lock() { return 0; }
  load_password() { return 0; }
  need_cmd() { return 0; }
  log_dispatch() { return 0; }
  write_last_run() { return 0; }
  do_fetch_repo() { printf 'fetch-sid-9 /workspace/owner_repo-9'; }
  do_prepare_maindir() { printf 'prep-sid-9 /workspace/owner_repo-9'; }
  create_session() { printf 'sess-1'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { return 0; }
  wait_session() { return 0; }
  api_get() { printf '{}'; }
  last_assistant_text() { printf 'work done'; }
  fetch_diff() { printf ''; }
  do_push_commit() { printf 'SABO_RESULT status=done branch=opencode/t1 sha=1111111111111111111111111111111111111111'; }
  scripted_remote_push() { printf 'abcdef0123456789abcdef0123456789abcdef01'; return 0; }
  remote_sha_of() { printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef'; }
  out_tmp="$(mktemp)"
  cmd_run "owner/repo" --ticket t1 --model opencode-go/minimax-m3.1-flash -- "do the thing" >"$out_tmp" 2>&1
  code=$?
  out="$(cat "$out_tmp")"
  rm -f "$out_tmp"
  case "$out" in
    *"BLOCKED push"*remote\ ref\ mismatch*) check "rejected-push-old-sha-message" "yes" "yes" ;;
    *) check "rejected-push-old-sha-message" "$out" "*BLOCKED push*remote ref mismatch*" ;;
  esac
  check "rejected-push-old-sha-nonzero" "$code" "1"
); set -e
# pr_url_for_head passes --base dev so a production-base PR is never reused.
tmp_prbase_state="$(mktemp -d)"
mkdir -p "$tmp_prbase_state/bin"
printf '#!/usr/bin/env bash\nprintf "%%s" "$*" >"%s/args.txt"\nprintf ""\n' "$tmp_prbase_state" >"$tmp_prbase_state/bin/gh-agent.sh"
chmod +x "$tmp_prbase_state/bin/gh-agent.sh"
SCRIPT_DIR="$tmp_prbase_state/bin" pr_url_for_head "owner/repo" "opencode/t1" >/dev/null 2>&1 || true
case "$(cat "$tmp_prbase_state/args.txt")" in
  *"--base dev"*) check "pr-lookup-uses-dev-base" "yes" "yes" ;;
  *) check "pr-lookup-uses-dev-base" "$(cat "$tmp_prbase_state/args.txt")" "*--base dev*" ;;
esac
case "$(cat "$tmp_prbase_state/args.txt")" in
  *"--head opencode/t1"*) check "pr-lookup-passes-head" "yes" "yes" ;;
  *) check "pr-lookup-passes-head" "$(cat "$tmp_prbase_state/args.txt")" "*--head opencode/t1*" ;;
esac
rm -rf "$tmp_prbase_state"
# Wrapper branch-name enforcement: a push reply for the wrong branch is
# BLOCKED by the wrapper (not just the prompt text), even with a matching
# remote SHA.
set +e
(
  acquire_repo_lock() { return 0; }
  load_password() { return 0; }
  need_cmd() { return 0; }
  log_dispatch() { return 0; }
  write_last_run() { return 0; }
  do_fetch_repo() { printf 'fetch-sid-9 /workspace/owner_repo-9'; }
  do_prepare_maindir() { printf 'prep-sid-9 /workspace/owner_repo-9'; }
  create_session() { printf 'sess-1'; }
  set_session_model() { return 0; }
  set_session_agent() { return 0; }
  send_prompt() { return 0; }
  wait_session() { return 0; }
  api_get() { printf '{}'; }
  last_assistant_text() { printf 'work done'; }
  fetch_diff() { printf ''; }
  do_push_commit() { printf 'SABO_RESULT status=done branch=opencode/other sha=abcdef0123456789abcdef0123456789abcdef01'; }
  remote_sha_of() { printf 'abcdef0123456789abcdef0123456789abcdef01'; }
  out_tmp="$(mktemp)"
  cmd_run "owner/repo" --ticket t1 --model opencode-go/minimax-m3.1-flash -- "do the thing" >"$out_tmp" 2>&1
  code=$?
  out="$(cat "$out_tmp")"
  rm -f "$out_tmp"
  case "$out" in
    *"BLOCKED push"*wrong\ branch*) check "wrapper-enforces-branch-name" "yes" "yes" ;;
    *) check "wrapper-enforces-branch-name" "$out" "*BLOCKED push*wrong branch*" ;;
  esac
  check "wrapper-enforces-branch-name-nonzero" "$code" "1"
); set -e
# Prep re-run: clean branch already on origin with recorded base proceeds.
case "$(maindir_prompt_of abc123 "")" in
  *"refs/remotes/origin/opencode/abc123 exists"*proceed\ to\ safe-attach*) check "prep-rerun-allowed-auto" "yes" "yes" ;;
  *) check "prep-rerun-allowed-auto" "$(maindir_prompt_of abc123 "")" "*refs/remotes/origin/... exists*proceed to safe-attach*" ;;
esac
case "$(maindir_prompt_of abc123 "release/1.2")" in
  *"refs/remotes/origin/opencode/abc123 exists"*proceed\ to\ safe-attach*) check "prep-rerun-allowed-ref" "yes" "yes" ;;
  *) check "prep-rerun-allowed-ref" "$(maindir_prompt_of abc123 "release/1.2")" "*refs/remotes/origin/... exists*proceed to safe-attach*" ;;
esac
case "$(maindir_prompt_of abc123 "")" in
  *"status=blocked reason=branch-has-commits"*) check "prep-rerun-keeps-blocked-commits" "yes" "yes" ;;
  *) check "prep-rerun-keeps-blocked-commits" "$(maindir_prompt_of abc123 "")" "*status=blocked reason=branch-has-commits*" ;;
esac
case "$(maindir_prompt_of abc123 "")" in
  *"status=blocked reason=dirty"*) _dirty=yes ;; *) _dirty=no ;;
esac
case "$(maindir_prompt_of abc123 "")" in
  *"status=blocked reason=wrong-base"*) _wrongbase=yes ;; *) _wrongbase=no ;;
esac
check "prep-rerun-keeps-protections" "$_dirty+$_wrongbase" "yes+yes"


# 40. G7 scripted push integration: real scripted-commit helper in a
# local clone fixture (bare remote). Done marker WITHOUT sha -> wrapper
# scripted-pushes, verifies pushed sha vs bare tip, opens PR. Stale
# marker sha ignored. Planted credential -> credential-blocked nonzero.
g7_setup() { # <root>
  G7_CLONE="$1/clone"; G7_BARE="$1/remote.git"
  git init -q -b main "$G7_CLONE" 2>/dev/null || git init -q "$G7_CLONE"
  git -C "$G7_CLONE" config user.email "test@example.com"
  git -C "$G7_CLONE" config user.name "test"
  git -C "$G7_CLONE" config commit.gpgsign false
  printf 'base\n' >"$G7_CLONE/file.txt"
  git -C "$G7_CLONE" add -A
  git -C "$G7_CLONE" commit -qm init
  git init -q --bare "$G7_BARE"
  git -C "$G7_CLONE" remote add origin "$G7_BARE"
  git -C "$G7_CLONE" push -q -u origin main
  git -C "$G7_CLONE" checkout -qb opencode/t1
}
g7_run() { # <state-dir> <marker> [scripted-push-rc] [pr-create-rc] ; prints cmd_run exit code
  (
    export RUN_WT_STATE="$1" G7_MARKER="$2" OPENCODE_EXEC_STATE="$1"
    export OPENCODE_REMOTE_LOCAL_CLONE_DIR="$G7_CLONE"
    acquire_repo_lock() { return 0; }
    load_password() { return 0; }
    need_cmd() { return 0; }
    log_dispatch() { printf '%s' "$7" >"$RUN_WT_STATE/reason.txt"; }
    write_last_run() { return 0; }
    do_fetch_repo() { printf 'fetch-sid-9 /workspace/owner_repo-9'; }
    do_prepare_maindir() { printf 'prep-sid-9 /workspace/owner_repo-9'; }
    create_session() { printf 'sess-1'; }
    set_session_model() { return 0; }
    set_session_agent() { return 0; }
    send_prompt() { return 0; }
    wait_session() { return 0; }
    api_get() { printf '{}'; }
    last_assistant_text() { printf 'work done'; }
    fetch_diff() { printf ''; }
    do_push_commit() { printf '%s' "$G7_MARKER"; }
    if [ -n "${3:-}" ]; then
      _g7_sc_rc="$3"
      scripted_remote_push() {
        if [ "$_g7_sc_rc" = "23" ]; then printf 'abcdef0123456789abcdef0123456789abcdef01'; fi
        return "$_g7_sc_rc"
      }
    fi
    remote_sha_of() { git --git-dir="$G7_BARE" rev-parse refs/heads/opencode/t1 2>/dev/null || printf ''; }
    pr_url_for_head() { printf ''; }
    mkdir -p "$RUN_WT_STATE/bin"
    if [ "${4:-0}" != "0" ]; then
      printf '#!/usr/bin/env bash\nexit %s\n' "$4" >"$RUN_WT_STATE/bin/pr-create.sh"
    else
      printf '#!/usr/bin/env bash\nprintf "https://github.com/owner/repo/pull/999"\n' >"$RUN_WT_STATE/bin/pr-create.sh"
    fi
    chmod +x "$RUN_WT_STATE/bin/pr-create.sh"
    SCRIPT_DIR="$RUN_WT_STATE/bin" cmd_run "owner/repo" --ticket t1 --model opencode-go/minimax-m3.1-flash -- "do the thing" >"$RUN_WT_STATE/out.txt" 2>&1
    printf '%s' "$?" >"$RUN_WT_STATE/code.txt"
  )
}
# Case 1: done marker without sha + real scripted push verified vs tip.
g7_root1="$(mktemp -d)"; g7_setup "$g7_root1"
printf 'work1\n' >>"$G7_CLONE/file.txt"
g7_state1="$(mktemp -d)"
set +e; g7_run "$g7_state1" "$(printf 'did work\nSABO_RESULT status=done branch=opencode/t1')"; set -e
_g7_tip1="$(git --git-dir="$G7_BARE" rev-parse refs/heads/opencode/t1 2>/dev/null || true)"
_g7_msg1="$(git --git-dir="$G7_BARE" log -1 --format=%s refs/heads/opencode/t1 2>/dev/null || true)"
check "g7-nosha-exit-zero" "$(cat "$g7_state1/code.txt")" "0"
check "g7-nosha-message-template" "$_g7_msg1" "build(t1): sabo dispatch"
case "$(cat "$g7_state1/out.txt")" in
  *"$_g7_tip1"*pull/999*) check "g7-nosha-reports-tip-and-pr" "yes" "yes" ;;
  *) check "g7-nosha-reports-tip-and-pr" "$(cat "$g7_state1/out.txt")" "*tip*pr*" ;;
esac
case "$(cat "$g7_state1/reason.txt")" in
  *"$_g7_tip1"*pull/999*) check "g7-nosha-logs-tip-and-pr" "yes" "yes" ;;
  *) check "g7-nosha-logs-tip-and-pr" "$(cat "$g7_state1/reason.txt")" "*tip*pr*" ;;
esac
# S2 remote outcome: pushed+verified success appends rc=0 row
# (repo=owner/repo, head=pushed sha), parseable by awk columns.
check "g7-nosha-outcome-rc0-row" \
  "$(awk -F'\t' -v t="t1" '$3==t {print $5","$6","$7}' "$g7_state1/dispatch-outcomes.tsv" 2>/dev/null || true)" \
  "owner/repo,0,$_g7_tip1"
check "g7-nosha-outcome-single-row" \
  "$(awk -F'\t' -v t="t1" '$3==t {n++} END {print n+0}' "$g7_state1/dispatch-outcomes.tsv" 2>/dev/null || true)" \
  "1"
rm -rf "$g7_root1" "$g7_state1"
# Case 2: stale sha field in marker is ignored (real tip verified).
g7_root2="$(mktemp -d)"; g7_setup "$g7_root2"
printf 'work2\n' >>"$G7_CLONE/file.txt"
g7_state2="$(mktemp -d)"
set +e; g7_run "$g7_state2" "$(printf 'did work\nSABO_RESULT status=done branch=opencode/t1 sha=1111111111111111111111111111111111111111')"; set -e
_g7_tip2="$(git --git-dir="$G7_BARE" rev-parse refs/heads/opencode/t1 2>/dev/null || true)"
check "g7-stale-sha-exit-zero" "$(cat "$g7_state2/code.txt")" "0"
case "$(cat "$g7_state2/out.txt")" in
  *"branch opencode/t1 sha $_g7_tip2"*) check "g7-stale-sha-ignored-tip-reported" "yes" "yes" ;;
  *) check "g7-stale-sha-ignored-tip-reported" "$(cat "$g7_state2/out.txt")" "*branch opencode/t1 sha <tip>*" ;;
esac
rm -rf "$g7_root2" "$g7_state2"
# Case 3: planted credential in clone -> credential-blocked, nonzero,
# session reply preserved, nothing pushed.
g7_root3="$(mktemp -d)"; g7_setup "$g7_root3"
printf 'token = "ghp_abcDEF1234567890abcDEF1234567890"\n' >"$G7_CLONE/planted.txt"
g7_state3="$(mktemp -d)"
set +e; g7_run "$g7_state3" "$(printf 'did work\nSABO_RESULT status=done branch=opencode/t1')"; set -e
check "g7-cred-exit-nonzero" "$(cat "$g7_state3/code.txt")" "1"
case "$(cat "$g7_state3/out.txt")" in
  *"BLOCKED push (credential-blocked"*) check "g7-cred-blocked-message" "yes" "yes" ;;
  *) check "g7-cred-blocked-message" "$(cat "$g7_state3/out.txt")" "*BLOCKED push (credential-blocked*" ;;
esac
case "$(cat "$g7_state3/out.txt")" in
  *"did work"*) check "g7-cred-reply-preserved" "yes" "yes" ;;
  *) check "g7-cred-reply-preserved" "$(cat "$g7_state3/out.txt")" "*did work*" ;;
esac
if git --git-dir="$G7_BARE" rev-parse --verify --quiet refs/heads/opencode/t1 >/dev/null 2>&1; then _g7_pushed=yes; else _g7_pushed=no; fi
check "g7-cred-nothing-pushed" "$_g7_pushed" "no"
if git -C "$G7_CLONE" diff --cached --quiet; then _g7_staged=clean; else _g7_staged=staged; fi
check "g7-cred-unstaged-restored" "$_g7_staged" "clean"
# S2 remote outcome (blocked choice: rc=1 row, never an rc=0 row).
check "g7-cred-outcome-rc1-row" \
  "$(awk -F'\t' -v t="t1" '$3==t {print $6}' "$g7_state3/dispatch-outcomes.tsv" 2>/dev/null || true)" \
  "1"
check "g7-cred-outcome-no-rc0-row" \
  "$(awk -F'\t' -v t="t1" '$3==t && $6=="0" {n++} END {print n+0}' "$g7_state3/dispatch-outcomes.tsv" 2>/dev/null || true)" \
  "0"
rm -rf "$g7_root3" "$g7_state3"

# Case 4: stubbed helper outcomes (scripted_remote_push seam): 10 maps
# to exit 0 + no-changes; 22/23/24 map to exit 1 with their messages
# and dispatch reasons (23 names the helper-printed local sha).
for _g7_sc in 10 22 23 24; do
  g7_root_sc="$(mktemp -d)"; g7_setup "$g7_root_sc"
  g7_state_sc="$(mktemp -d)"
  set +e; g7_run "$g7_state_sc" "$(printf 'did work\nSABO_RESULT status=done branch=opencode/t1')" "$_g7_sc"; set -e
  _g7_sc_code="$(cat "$g7_state_sc/code.txt")"
  _g7_sc_out="$(cat "$g7_state_sc/out.txt")"
  _g7_sc_reason="$(cat "$g7_state_sc/reason.txt" 2>/dev/null || true)"
  case "$_g7_sc" in
    10)
      check "g7-stub10-exit-zero" "$_g7_sc_code" "0"
      case "$_g7_sc_out" in *"no changes (nothing to push)"*) check "g7-stub10-message" "yes" "yes" ;; *) check "g7-stub10-message" "$_g7_sc_out" "*no changes*" ;; esac
      case "$_g7_sc_reason" in *"no-changes"*) check "g7-stub10-reason" "yes" "yes" ;; *) check "g7-stub10-reason" "$_g7_sc_reason" "*no-changes*" ;; esac
      ;;
    22)
      check "g7-stub22-exit-one" "$_g7_sc_code" "1"
      case "$_g7_sc_out" in *"BLOCKED push (wrong branch"*) check "g7-stub22-message" "yes" "yes" ;; *) check "g7-stub22-message" "$_g7_sc_out" "*wrong branch*" ;; esac
      case "$_g7_sc_reason" in *"push-blocked"*) check "g7-stub22-reason" "yes" "yes" ;; *) check "g7-stub22-reason" "$_g7_sc_reason" "*push-blocked*" ;; esac
      ;;
    23)
      check "g7-stub23-exit-one" "$_g7_sc_code" "1"
      case "$_g7_sc_out" in *"ERROR push failed"*"abcdef0123456789abcdef0123456789abcdef01"*) check "g7-stub23-message" "yes" "yes" ;; *) check "g7-stub23-message" "$_g7_sc_out" "*push failed*sha*" ;; esac
      case "$_g7_sc_reason" in *"push-failed abcdef0123456789abcdef0123456789abcdef01"*) check "g7-stub23-reason" "yes" "yes" ;; *) check "g7-stub23-reason" "$_g7_sc_reason" "*push-failed*" ;; esac
      check "g7-stub23-outcome-rc1-row" \
        "$(awk -F'\t' -v t="t1" '$3==t {print $6","$7}' "$g7_state_sc/dispatch-outcomes.tsv" 2>/dev/null || true)" \
        "1,abcdef0123456789abcdef0123456789abcdef01"
      ;;
    24)
      check "g7-stub24-exit-one" "$_g7_sc_code" "1"
      case "$_g7_sc_out" in *"ERROR scripted push failed (exit 24"*) check "g7-stub24-message" "yes" "yes" ;; *) check "g7-stub24-message" "$_g7_sc_out" "*exit 24*" ;; esac
      case "$_g7_sc_reason" in *"push-blocked"*) check "g7-stub24-reason" "yes" "yes" ;; *) check "g7-stub24-reason" "$_g7_sc_reason" "*push-blocked*" ;; esac
      ;;
  esac
  rm -rf "$g7_root_sc" "$g7_state_sc"
done

# Case 5: pr-create fails (exit 7) AFTER a verified push -> wrapper
# nonzero, exactly one terminal outcome row rc=1 head=pushed sha,
# NO rc=0 row (rc=0 only after a non-empty PR URL is confirmed).
g7_root5="$(mktemp -d)"; g7_setup "$g7_root5"
printf 'work5\n' >>"$G7_CLONE/file.txt"
g7_state5="$(mktemp -d)"
set +e; g7_run "$g7_state5" "$(printf 'did work\nSABO_RESULT status=done branch=opencode/t1')" "" 7; set -e
_g7_tip5="$(git --git-dir="$G7_BARE" rev-parse refs/heads/opencode/t1 2>/dev/null || true)"
check "g7-prfail-exit-one" "$(cat "$g7_state5/code.txt")" "1"
check "g7-prfail-outcome-rc1-row" \
  "$(awk -F'\t' -v t="t1" '$3==t {print $6","$7}' "$g7_state5/dispatch-outcomes.tsv" 2>/dev/null || true)" \
  "1,$_g7_tip5"
check "g7-prfail-outcome-no-rc0-row" \
  "$(awk -F'\t' -v t="t1" '$3==t && $6=="0" {n++} END {print n+0}' "$g7_state5/dispatch-outcomes.tsv" 2>/dev/null || true)" \
  "0"
check "g7-prfail-outcome-single-row" \
  "$(awk -F'\t' -v t="t1" '$3==t {n++} END {print n+0}' "$g7_state5/dispatch-outcomes.tsv" 2>/dev/null || true)" \
  "1"
rm -rf "$g7_root5" "$g7_state5"

remote_test_finish
