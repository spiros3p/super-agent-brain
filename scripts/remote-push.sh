#!/usr/bin/env bash
# remote-push.sh - sourced library: push flow - finish session in the main
# clone, strict marker gate, scripted_remote_push via scripted-commit.sh,
# pushed-SHA verification, and dev-PR open/reuse - plus cmd_run, which runs
# the build session and then this flow. Sourced by
# remote-opencode-exec.sh; same shell process (lock FDs/globals shared).
# shellcheck disable=SC2154 # SCRIPT_DIR set by the entry before sourcing
# shellcheck disable=SC2034 # globals assigned here are consumed by sibling remote-* libs (one shell process)


# Commit+push helpers (owner decision 2026-11-30: remote build runs deliver a
# pushed branch + dev PR; audits/architect stay read-only and never push).
# Only build/build-fallback push; --no-push suppresses push+PR for any lane.
lane_allows_push() {
  case "${1:-}" in
    build|build-fallback) return 0 ;;
    *) return 1 ;;
  esac
}


# One-line commit summary: first non-empty line of the task reply (or the
# ticket when empty), single-spaced, capped at 72 chars.
push_summary_of() {
  local text="${1:-}" fallback="${2:-}"
  local line
  line="$(printf '%s' "$text" | sed -n '/[^[:space:]]/{s/^[[:space:]]*//;s/[[:space:]]*$//;p;q;}')"
  [ -n "$line" ] || line="$fallback"
  line="$(printf '%s' "$line" | LC_ALL=C tr -cd 'A-Za-z0-9 .,:/()#&_+-')"
  line="$(printf '%s' "$line" | tr '\t' ' ' | tr -s ' ' | sed 's/^ //;s/ $//')"
  printf '%.72s' "$line"
}


# Commit title: <lane>(<ticket>): <summary>.
push_title_of() {
  local lane="${1:-}" ticket="${2:-}" summary="${3:-}"
  printf '%s(%s): %s' "$lane" "$ticket" "$summary"
}


# Fixed finish-session prompt for the same clone (agent build, audit-p0
# G7): the model NEVER stages, commits, or pushes. It leaves changes
# uncommitted and ends with the done marker (sha optional, ignored if
# present); the wrapper runs the scripted-commit helper itself. Refuses
# a wrong branch (not opencode/<ticket>, or dev/main/production) and
# empty changes (marker blocked reason=no-changes, skipped cleanly).
# Never merge/tag/base=production.
finish_prompt_of() {
  local ticket="${1:-}" lane="${2:-}"
  local branch
  branch="$(maindir_branch_of "$ticket")" || return 64
  case "$lane" in
    build|build-fallback) ;;
    *) echo "remote-opencode-exec: finish lane must be build/build-fallback (got '$lane')" >&2; return 64 ;;
  esac
  printf 'On branch %s: leave all changes uncommitted. Do not stage, commit, or push anything; the wrapper stages, credential-scans, commits, and pushes itself after your reply, so never run any git staging, committing, or pushing commands. If git status --porcelain is empty, do nothing and finish with final line SABO_RESULT status=blocked reason=no-changes (nothing after the final line). Check the current branch (git branch --show-current): if it is not %s, or is dev, main, or production, finish with final line SABO_RESULT status=blocked reason=wrong-branch (nothing after the final line). Otherwise finish with final line exactly SABO_RESULT status=done branch=%s; nothing after the final line. The sha field is optional and ignored if present; do not create any commit to manufacture one. Do not merge, do not tag, never use base production. On refusal the final line is instead SABO_RESULT status=blocked reason=<single-token-no-spaces> as specified above; nothing after it.' \
    "$branch" "$branch" "$branch"
}


# Local clone for the scripted push (audit-p0 G7): OPENCODE_REMOTE_
# LOCAL_CLONE_DIR wins; otherwise the clone dir path from the runner
# session (same path when the runner shares this filesystem).
remote_local_clone_dir_of() {
  if [ -n "${OPENCODE_REMOTE_LOCAL_CLONE_DIR:-}" ]; then
    printf '%s' "$OPENCODE_REMOTE_LOCAL_CLONE_DIR"
    return 0
  fi
  printf '%s' "${1:-}"
}


# Scripted stage/scan/commit/push in the local clone via the shared
# helper. Prints only the sha on stdout (0 and 23); returns the helper
# codes (0 pushed, 10 no-changes, 21 credential, 22 wrong-branch,
# 23 push-failed, 24 other). A 21 may be the helper's post-commit
# gitleaks range scan: the commit then stays local/unpushed in the
# clone and the wrapper maps it exactly like a staged-scan 21 below.
# Seam stubbed by fixture tests.
scripted_remote_push() {
  ( close_lock_fds_in_child; scripted_commit_push "${1:-}" "${2:-}" "${3:-}" "${4:-}" )
}


# PR base guard: never production.
pr_base_check() {
  case "${1:-}" in
    production) echo "remote-opencode-exec: PR base must never be production" >&2; return 64 ;;
    "") echo "remote-opencode-exec: PR base is required" >&2; return 64 ;;
    *) return 0 ;;
  esac
}


# Existing PR URL for a head on the dev base only (empty when none).
# --base dev is always passed so an open PR to another base (e.g.
# production) is never reused. Stubbed in offline tests.
pr_url_for_head() {
  local repo="$1" head="$2"
  ( close_lock_fds_in_child; "$SCRIPT_DIR/gh-agent.sh" pr list --repo "$repo" --head "$head" --base dev --json url \
    --jq '.[0].url // empty' ) 2>/dev/null || true
}


# Remote SHA of refs/heads/<branch> (opencode/<ticket> includes its slash).
# Verified after the scripted push: the pushed SHA (from the helper,
# never a model-claimed marker sha) must equal the remote ref,
# otherwise the push did not land (stale/old SHA rejected).
remote_sha_of() {
  local repo="$1" branch="$2"
  ( close_lock_fds_in_child; "$SCRIPT_DIR/gh-agent.sh" api "repos/$repo/git/ref/heads/$branch" \
    --jq '.object.sha // empty' ) 2>/dev/null || true
}


# True when the remote ref for <branch> equals <sha>.
verify_push_sha() {
  local repo="${1:-}" branch="${2:-}" sha="${3:-}"
  [ -n "$repo" ] && [ -n "$branch" ] && [ -n "$sha" ] || return 1
  case "$sha" in
    *[!0-9a-fA-F]*) return 1 ;;
  esac
  [ "${#sha}" -eq 40 ] || return 1
  local remote
  remote="$(close_lock_fds_in_child; remote_sha_of "$repo" "$branch")"
  [ -n "$remote" ] || return 1
  [ "$remote" = "$sha" ]
}


# Shared finish session in the same clone (agent build, audit-p0 G7):
# the model leaves changes uncommitted and ends with the done marker;
# the wrapper scripted-pushes itself afterwards (never prompted to
# commit/push). Prints the full finish reply on stdout; sid in
# LAST_PUSH_SID. Returns the wait code. Name kept for the fixture seam.
do_push_commit() {
  local dir="$1" ticket="${2:-}" lane="${3:-}" model="${4:-}" variant="${5:-}" summary="${6:-}"
  maindir_branch_of "$ticket" >/dev/null || return 64
  local prompt sid msg
  prompt="$(close_lock_fds_in_child; finish_prompt_of "$ticket" "$lane")" || return 64
  check_prompt_for_secrets "$prompt" || return 64
  check_prompt_risk "$prompt" || return 64
  sid="$(close_lock_fds_in_child; create_session "$dir")"
  LAST_PUSH_SID="$sid"
  set_session_model "$sid" "$model" "$variant"
  set_session_agent "$sid" "build"
  send_prompt "$sid" "$prompt"
  wait_session "$sid" || return $?
  msg="$(close_lock_fds_in_child; api_get "/api/session/$sid/message?order=desc&limit=10" | last_assistant_text)"
  if [ -z "$msg" ]; then
    local _poll_rc=0
    poll_for_reply "$sid" >/dev/null 2>&1 || _poll_rc=$?
    if [ "$_poll_rc" -eq 1 ] || [ "$_poll_rc" -eq 2 ]; then
      interrupt_session_and_verify "$sid"
    fi
    msg="$(close_lock_fds_in_child; api_get "/api/session/$sid/message?order=desc&limit=10" | last_assistant_text)"
  fi
  [ -n "$msg" ] || die "push: empty assistant reply (session $sid)" 1
  printf '%s' "$msg"
}


cmd_run() {
  [ "$#" -ge 1 ] || { usage >&2; exit 64; }
  local repo="$1"; shift
  REMOTE_LOG_REPO="$repo"
  REMOTE_CONFIRM_REPO="$repo"
  local ref="" prompt="" lane="build" model="${OPENCODE_RUNNER_MODEL:-}" variant_flag="" ticket_flag="" architect_reason="" no_push=0 task_class="" task_class_given=0
  # Optional ref: next positional that does not start with '-'.
  if [ "$#" -ge 1 ]; then
    case "$1" in
      -*) ;;
      *) ref="$1"; shift ;;
    esac
  fi
  # Heuristic: a ref that contains '=' or looks like a sentence is the prompt.
  case "$ref" in
    *"="*|*" "*) prompt="$ref"; ref="" ;;
  esac
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --lane) lane="${2:?--lane needs a value}"; shift 2 ;;
      --lane=*) lane="${1#--lane=}"; shift ;;
      --title) [ "$#" -ge 2 ] || { echo "remote-opencode-exec: --title needs a value" >&2; exit 64; }; shift 2 ;; # ignored, never sent
      --title=*) shift ;; # ignored, never sent
      --prompt) prompt="${2:?--prompt needs a value}"; shift 2 ;;
      --prompt=*) prompt="${1#--prompt=}"; shift ;;
      --model) model="${2:?--model needs a value}"; shift 2 ;;
      --model=*) model="${1#--model=}"; shift ;;
      --variant) variant_flag="${2:?--variant needs a value}"; shift 2 ;;
      --variant=*) variant_flag="${1#--variant=}"; shift ;;
      --architect-reason) architect_reason="${2:?--architect-reason needs a value}"; shift 2 ;; # enforced below; never sent
      --architect-reason=*) architect_reason="${1#--architect-reason=}"; shift ;;
      --flagship-reason) architect_reason="${2:?--flagship-reason needs a value}"; shift 2 ;; # alias, same handling
      --flagship-reason=*) architect_reason="${1#--flagship-reason=}"; shift ;;
      --worktree) echo "remote-opencode-exec: --worktree removed by ADR-009 (main-dir prep is mandatory for every run)" >&2; exit 64 ;;
      --no-push) no_push=1; shift ;;
      --ticket) ticket_flag="${2:?--ticket needs a value}"; shift 2 ;;
      --ticket=*) ticket_flag="${1#--ticket=}"; shift ;;
      --task-class) task_class="${2:?--task-class needs a value}"; task_class_given=1; shift 2 ;;
      --task-class=*) task_class="${1#--task-class=}"; task_class_given=1; shift ;;
      --owner-confirmation) REMOTE_OWNER_CONFIRMATION="${2:?--owner-confirmation needs a value}"; shift 2 ;;
      --owner-confirmation=*) REMOTE_OWNER_CONFIRMATION="${1#--owner-confirmation=}"; shift ;;
      --) shift; prompt="$*"; break ;;
      -h|--help) usage; exit 0 ;;
      -*) echo "remote-opencode-exec: unknown flag $1" >&2; exit 64 ;;
      *) prompt="$*"; break ;;
    esac
  done
  case "$lane" in
    build|build-fallback|audits|audits-fallback|architect|architect-fallback) ;;
    *) echo "remote-opencode-exec: remote allows build/build-fallback plus the read-only audits/architect lanes (lane=$lane); review/planning/decisions stay local (scripts/opencode-exec.sh --lane review)" >&2; exit 64 ;;
  esac
  case "$repo" in
    */*) ;;
    *) die "run needs <owner/repo>" 64 ;;
  esac
  [ -n "$prompt" ] || die "run needs a prompt (--prompt <text> or -- <text>)" 64
  [ -n "$model" ] || { echo "remote-opencode-exec: run needs --model providerID/id (or OPENCODE_RUNNER_MODEL)" >&2; exit 64; }
  # check_model_allowed covers the providerID/id shape check (dispatch-rules.sh).
  check_model_allowed "$model" || exit 64
  dr_reason_cntrl_ok "remote-opencode-exec:" "$architect_reason" || exit 64
  NEEDS_REASON="$(dr_needs_reason "$lane" "$model")"
  dr_reason_presence_ok "remote-opencode-exec:" remote "$NEEDS_REASON" "$architect_reason" "$lane" "$model" || exit 64
  # Task class (parity with local opencode-exec.sh/dispatch-guard.sh): threaded
  # into the prompt header and every dispatch-log row; defaults preserve the
  # historical rows (build, architecture for architect lanes).
  if [ "$task_class_given" = "0" ]; then
    case "$lane" in
      architect|architect-*) task_class="architecture" ;;
      *) task_class="build" ;;
    esac
  fi
  dr_task_class_ok "remote-opencode-exec:" "$task_class" || exit 64
  dr_flagship_class_ok "remote-opencode-exec:" "$NEEDS_REASON" "$task_class" || exit 64
  # Dispatch-log reason for this run: the architect reason when present (the
  # audit evidence audit-lane-dispatch.sh checks), else the status string.
  remote_run_reason() { # <status-or-empty>
    if [ -n "${architect_reason:-}" ]; then printf '%s' "${architect_reason//$'\t'/ }"; else printf '%s' "$1"; fi
  }
  local lane_file agent lane_variant variant full_prompt
  lane_file="$(lane_file_of "$lane")"
  [ -f "$lane_file" ] || { echo "remote-opencode-exec: unknown lane: $lane (missing $lane_file)" >&2; exit 64; }
  agent="$(lane_agent_of "$lane")"
  [ -n "$agent" ] || agent="build"
  # Read-only lanes always run with the plan agent (edit/bash denied),
  # even when the lane file declares build (architect family does).
  case "$lane" in
    audits|audits-fallback|architect|architect-fallback) agent="plan" ;;
  esac
  case "$agent" in
    build|plan) ;;
    *) echo "remote-opencode-exec: lane $lane has bad agent: $agent" >&2; exit 64 ;;
  esac
  lane_variant="$(lane_variant_of "$lane")"
  variant="$(resolve_variant "$variant_flag" "$lane_variant")"
  # Main-dir prep is mandatory for every run: --ticket required at the
  # wrapper level, not just the guard.
  maindir_branch_of "$ticket_flag" >/dev/null || { echo "remote-opencode-exec: run needs --ticket <short> (main-dir prep is mandatory)" >&2; exit 64; }
  maindir_ref_check "$ref" || exit 64
  local header_ticket="$ticket_flag"
  full_prompt="$(remote_task_prompt_of "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$prompt")" || exit 64
  full_prompt="$full_prompt
Work only in this main checkout directory. Do not stage, commit, or push; leave changes uncommitted (the wrapper scripted-pushes post-session)."
  # S4 owner-confirmation binding (scripts/owner-confirm.sh header):
  # hash the brief text with ALL trailing newlines stripped ($prompt,
  # before the lane header in $full_prompt) once; every later
  # check_prompt_risk in this run -- raw prompt, header-augmented
  # prompt, fixed internal prompts -- verifies against this same
  # ticket+hash binding.
  REMOTE_CONFIRM_TICKET="$ticket_flag"
  REMOTE_CONFIRM_BRIEF_SHA256=""
  if [ -n "$REMOTE_OWNER_CONFIRMATION" ]; then
    command -v sha256sum >/dev/null 2>&1 || { echo "remote-opencode-exec: cannot compute brief sha256 (sha256sum missing) for --owner-confirmation ticket $ticket_flag" >&2; exit 64; }
    local _h_in="$prompt"
    while [[ $_h_in == *$'\n' ]]; do _h_in="${_h_in::-1}"; done
    REMOTE_CONFIRM_BRIEF_SHA256="$(printf '%s' "$_h_in" | sha256sum | awk '{print $1}')"
    [[ "$REMOTE_CONFIRM_BRIEF_SHA256" =~ ^[0-9a-f]{64}$ ]] || { echo "remote-opencode-exec: cannot compute brief sha256 for --owner-confirmation ticket $ticket_flag; refusing" >&2; exit 64; }
  fi
  check_prompt_for_secrets "$prompt" || exit 64
  check_prompt_risk "$prompt" || exit 64
  check_prompt_for_secrets "$full_prompt" || exit 64
  check_prompt_risk "$full_prompt" || exit 64
  check_prompt_for_secrets "Run fetch-repo $repo $ref and reply with printed directory" || exit 64
  check_prompt_risk "Run fetch-repo $repo $ref and reply with printed directory" || exit 64
  remote_max_concurrent >/dev/null || exit 64
  acquire_repo_lock "$repo"
  acquire_remote_slot
  load_password
  need_cmd curl; need_cmd jq; need_cmd flock
  local out dir sid msg diff prep_code=0 wait_code=0
  out="$(close_lock_fds_in_child; fetch_prep_dir_of "$repo" "$ref" "$ticket_flag" "$model" "$variant")" || prep_code=$?
  if [ "$prep_code" -eq 2 ]; then
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason blocked)"
    exit 2
  elif [ "$prep_code" -ne 0 ]; then
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason timeout)"
    exit "$prep_code"
  fi
  dir="${out#* }"
  sid="$(close_lock_fds_in_child; create_session "$dir")"
  set_session_model "$sid" "$model" "$variant"
  set_session_agent "$sid" "$agent"
  send_prompt "$sid" "$full_prompt"
  wait_session "$sid" || wait_code=$?
  if [ "$wait_code" -eq 2 ]; then
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason blocked)"
    exit 2
  elif [ "$wait_code" -ne 0 ]; then
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason timeout)"
    exit "$wait_code"
  fi
  msg="$(close_lock_fds_in_child; api_get "/api/session/$sid/message?order=desc&limit=10" | last_assistant_text)"
  if [ -z "$msg" ]; then
    local _poll_rc=0
    poll_for_reply "$sid" >/dev/null 2>&1 || _poll_rc=$?
    if [ "$_poll_rc" -eq 1 ] || [ "$_poll_rc" -eq 2 ]; then
      interrupt_session_and_verify "$sid"
    fi
    msg="$(close_lock_fds_in_child; api_get "/api/session/$sid/message?order=desc&limit=10" | last_assistant_text)"
  fi
  if [ -z "$msg" ]; then
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason timeout)"
    die "run: empty assistant reply (session $sid)" 1
  fi
  printf '%s\n' "$msg"
  # Run diff is best-effort-with-warning (unlike review-handoff, which
  # is fail-closed): a fetch_diff failure warns loudly naming session +
  # dir and the run continues — except --no-push runs, where the diff
  # IS the deliverable, so failure exits nonzero.
  local diff_rc=0
  diff="$(close_lock_fds_in_child; fetch_diff "$dir" 2>/dev/null)" || diff_rc=$?
  if [ "$diff_rc" -eq 0 ]; then
    printf '\n--- diff (session %s) ---\n' "$sid"
    printf '%s\n' "$diff"
  else
    echo "remote-opencode-exec: WARN: diff unavailable for session $sid dir $dir (fetch_diff exit $diff_rc); continuing best-effort" >&2
    if [ "$no_push" -eq 1 ]; then
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason diff-unavailable)"
      write_last_run "$header_ticket" "$sid" "$lane" "$agent" "$model" "$variant" "$dir" "$task_class"
      return 1
    fi
  fi
  # Read-only lanes and --no-push stop here (no commit, no push, no PR).
  if [ "$no_push" -eq 1 ] || ! lane_allows_push "$lane"; then
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason "")"
    write_last_run "$header_ticket" "$sid" "$lane" "$agent" "$model" "$variant" "$dir" "$task_class"
    return 0
  fi
  # Build lanes: finish session (model never commits), then the wrapper
  # scripted-pushes in the local clone, verifies, opens dev PR.
  local summary push_msg push_sha branch parsed_push pstatus_push pr_base pr_head pr_title pr_body pr_url
  summary="$(close_lock_fds_in_child; push_summary_of "$msg" "$ticket_flag")"
  [ -n "$summary" ] || summary="$ticket_flag"
  push_msg="$(close_lock_fds_in_child; do_push_commit "$dir" "$ticket_flag" "$lane" "$model" "$variant" "$summary")" || {
    local push_code=$?
    log_outcome "$ticket_flag" "$lane" "$repo" 1 ""
    if [ "$push_code" -eq 2 ]; then
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason blocked)"
    else
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-timeout)"
    fi
    return "$push_code"
  }
  printf '\n--- finish (session %s) ---\n%s\n' "$LAST_PUSH_SID" "$push_msg"
  branch="$(close_lock_fds_in_child; maindir_branch_of "$ticket_flag")"
  # Marker-gated (G6/G7): no strict final line = hard error with the full
  # transcript saved; never a push. Status/branch come only from the
  # marker line (prose ignored); any marker sha is OPTIONAL and IGNORED.
  if ! parsed_push="$(close_lock_fds_in_child; require_final_result "$push_msg" "$ticket_flag" "$LAST_PUSH_SID")"; then
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
    log_outcome "$ticket_flag" "$lane" "$repo" 1 ""
    return 1
  fi
  pstatus_push="$(result_value_of "$parsed_push" status || true)"
  if [ "$pstatus_push" = "blocked" ] && [ "$(result_value_of "$parsed_push" reason || true)" = "no-changes" ]; then
    printf 'no changes (nothing to push)\n'
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason no-changes)"
    write_last_run "$header_ticket" "$LAST_PUSH_SID" "$lane" "$agent" "$model" "$variant" "$dir" "$task_class"
    return 0
  fi
  if [ "$pstatus_push" != "done" ]; then
    printf '%s\n' "$push_msg" >&2
    echo "remote-opencode-exec: BLOCKED push (session $LAST_PUSH_SID, reason=$(result_value_of "$parsed_push" reason || true))" >&2
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
    log_outcome "$ticket_flag" "$lane" "$repo" 1 ""
    return 1
  fi
  # Wrapper branch-name enforcement (not just the prompt text): the
  # marker branch must name opencode/<ticket>. A done marker naming any
  # other branch is blocked here so it can never pass as pushed.
  if [ "$(result_value_of "$parsed_push" branch || true)" != "$branch" ]; then
    printf '%s\n' "$push_msg" >&2
    echo "remote-opencode-exec: BLOCKED push (wrong branch in finish reply, session $LAST_PUSH_SID)" >&2
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
    log_outcome "$ticket_flag" "$lane" "$repo" 1 ""
    return 1
  fi
  # Scripted push in the local clone (audit-p0 G7). The pushed sha comes
  # from the helper stdout, NEVER from the marker (marker sha ignored).
  local clone_dir sc_out="" sc_rc=0 sc_err=""
  clone_dir="$(close_lock_fds_in_child; remote_local_clone_dir_of "$dir")"
  sc_err="$(close_lock_fds_in_child; mktemp 2>/dev/null || true)"
  if [ -n "$sc_err" ]; then
    sc_out="$(close_lock_fds_in_child; scripted_remote_push "$clone_dir" "$branch" "$ticket_flag" "$(close_lock_fds_in_child; scripted_commit_message_of "$lane" "$ticket_flag")" 2>"$sc_err")" || sc_rc=$?
    without_lock_fds cat "$sc_err" >&2 2>/dev/null || true
    without_lock_fds rm -f "$sc_err"
  else
    sc_out="$(close_lock_fds_in_child; scripted_remote_push "$clone_dir" "$branch" "$ticket_flag" "$(close_lock_fds_in_child; scripted_commit_message_of "$lane" "$ticket_flag")")" || sc_rc=$?
  fi
  push_sha="$sc_out"
  # Blocked/push-fail outcome head: local clone HEAD when readable locally
  # (empty otherwise; push-fail prefers the helper-printed local sha).
  local clone_head=""
  clone_head="$(close_lock_fds_in_child; git -C "$clone_dir" rev-parse HEAD 2>/dev/null || true)"
  case "$sc_rc" in
    0) ;;
    10)
      printf 'no changes (nothing to push)\n'
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason no-changes)"
      write_last_run "$header_ticket" "$LAST_PUSH_SID" "$lane" "$agent" "$model" "$variant" "$dir" "$task_class"
      return 0 ;;
    21)
      printf '%s\n' "$push_msg" >&2
      echo "remote-opencode-exec: BLOCKED push (credential-blocked, session $LAST_PUSH_SID, clone $clone_dir; a range-scan block leaves its local commit unpushed in the clone); session reply preserved above and in log" >&2
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
      log_outcome "$ticket_flag" "$lane" "$repo" 1 "$clone_head"
      return 1 ;;
    22)
      printf '%s\n' "$push_msg" >&2
      echo "remote-opencode-exec: BLOCKED push (wrong branch, scripted commit refused branch in clone $clone_dir, session $LAST_PUSH_SID)" >&2
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
      log_outcome "$ticket_flag" "$lane" "$repo" 1 "$clone_head"
      return 1 ;;
    23)
      echo "remote-opencode-exec: ERROR push failed (session $LAST_PUSH_SID): local commit ${push_sha:-unknown} on $branch in $clone_dir exists and is not pushed" >&2
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason "push-failed ${push_sha:-unknown}")"
      log_outcome "$ticket_flag" "$lane" "$repo" 1 "${push_sha:-$clone_head}"
      return 1 ;;
    *)
      printf '%s\n' "$push_msg" >&2
      echo "remote-opencode-exec: ERROR scripted push failed (exit $sc_rc, session $LAST_PUSH_SID, clone $clone_dir)" >&2
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
      log_outcome "$ticket_flag" "$lane" "$repo" 1 "${push_sha:-$clone_head}"
      return 1 ;;
  esac
  # Remote verification: the scripted pushed SHA must equal
  # refs/heads/<branch> on origin. A stale/old SHA means the push did not land.
  if ! verify_push_sha "$repo" "$branch" "$push_sha"; then
    printf '%s\n' "$push_msg" >&2
    echo "remote-opencode-exec: BLOCKED push (remote ref mismatch for $branch sha $push_sha, session $LAST_PUSH_SID)" >&2
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
    log_outcome "$ticket_flag" "$lane" "$repo" 1 "${push_sha:-$clone_head}"
    return 1
  fi
  # Push verified against the remote ref, but no terminal outcome row
  # yet: rc=0 is appended only after a non-empty PR URL is confirmed
  # below; every post-push failure exit appends rc=1 (head=push_sha)
  # first, so exactly one terminal outcome row lands per run.
  pr_base="dev"
  pr_base_check "$pr_base" || { log_outcome "$ticket_flag" "$lane" "$repo" 1 "$push_sha"; exit 64; }
  pr_head="$branch"
  pr_title="$(close_lock_fds_in_child; push_title_of "$lane" "$ticket_flag" "$summary")"
  pr_body="Remote $lane build for ticket $ticket_flag (session $sid, finish session $LAST_PUSH_SID; scripted push by wrapper). Branch $branch SHA $push_sha."
  check_prompt_for_secrets "$pr_title $pr_body" || { log_outcome "$ticket_flag" "$lane" "$repo" 1 "$push_sha"; exit 64; }
  check_prompt_risk "$pr_title $pr_body" || { log_outcome "$ticket_flag" "$lane" "$repo" 1 "$push_sha"; exit 64; }
  pr_url="$(close_lock_fds_in_child; pr_url_for_head "$repo" "$pr_head" 2>/dev/null || true)"
  if [ -z "$pr_url" ]; then
    local pr_code=0
    pr_url="$(close_lock_fds_in_child; OPENCODE_TICKET="$ticket_flag" OPENCODE_AGENT="$agent" OPENCODE_MODEL="$model" "$SCRIPT_DIR/pr-create.sh" --repo "$repo" --base "$pr_base" --head "$pr_head" --title "$pr_title" --body "$pr_body")" || pr_code=$?
    if [ "$pr_code" -ne 0 ]; then
      echo "remote-opencode-exec: PR creation failed for $pr_head (pr-create exit $pr_code)" >&2
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
      log_outcome "$ticket_flag" "$lane" "$repo" 1 "$push_sha"
      return 1
    fi
  fi
  if [ -z "$pr_url" ]; then
    echo "remote-opencode-exec: BLOCKED push (PR creation failed for $pr_head)" >&2
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
    log_outcome "$ticket_flag" "$lane" "$repo" 1 "$push_sha"
    return 1
  fi
  # Non-empty PR URL confirmed (reused or just created): the single
  # terminal rc=0 outcome row (head = pushed sha) — governor evidence.
  log_outcome "$ticket_flag" "$lane" "$repo" 0 "$push_sha"
  printf 'branch %s sha %s\nPR %s\n' "$branch" "$push_sha" "$pr_url"
  log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason "pushed $push_sha $pr_url")"
  write_last_run "$header_ticket" "$LAST_PUSH_SID" "$lane" "$agent" "$model" "$variant" "$dir" "$task_class"
}
