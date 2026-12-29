#!/usr/bin/env bash
# remote-maintenance.sh - sourced library: fetch-repo session, main-dir
# prep (branch/ref/prompt/path+branch verification), review-handoff, and
# the health/fetch maintenance commands. Sourced by
# remote-opencode-exec.sh; same shell process (lock FDs/globals shared).
# shellcheck disable=SC2154 # SCRIPT_DIR set by the entry before sourcing
# shellcheck disable=SC2034 # globals assigned here are consumed by sibling remote-* libs (one shell process)


# Branch naming for the main-dir flow: the remote build runs on branch
# opencode/<ticket> in the repo main checkout, then build inside it.
maindir_branch_of() {
  local t="${1:-}"
  [ -n "$t" ] || { echo "remote-opencode-exec: run needs --ticket <short>" >&2; return 64; }
  case "$t" in
    *';'*|*'&'*|*'`'*|*'$'*|*' '*|*$'\t'*|*$'\n'*)
      echo "remote-opencode-exec: bad ticket '$t'" >&2; return 64 ;;
  esac
  case "$t" in
    [A-Za-z0-9]*)
      case "$t" in
        *[!A-Za-z0-9._-]*|*..*|*//*) echo "remote-opencode-exec: bad ticket '$t'" >&2; return 64 ;;
      esac
      ;;
    *) echo "remote-opencode-exec: bad ticket '$t'" >&2; return 64 ;;
  esac
  printf 'opencode/%s' "$t"
}


# Validate a ref against the allowlist ([A-Za-z0-9._/-], start
# alphanumeric). Empty is OK (auto-derive: never silently assume dev).
# Rejects ; & whitespace / newline plus .. and // explicitly.
maindir_ref_check() {
  local r="${1:-}"
  [ -z "$r" ] && return 0
  case "$r" in
    *';'*|*'&'*|*'`'*|*'$'*|*' '*|*$'\t'*|*$'\n'*|*'"'*|*"'"*|*'\\'*)
      echo "remote-opencode-exec: bad ref '$r'" >&2; return 64 ;;
  esac
  case "$r" in
    [A-Za-z0-9]*)
      case "$r" in
        *[!A-Za-z0-9._/-]*|*..*|*//*) echo "remote-opencode-exec: bad ref '$r'" >&2; return 64 ;;
      esac
      ;;
    *) echo "remote-opencode-exec: bad ref '$r'" >&2; return 64 ;;
  esac
  return 0
}


maindir_ref_of() {
  local r="${1:-}"
  if [ -z "$r" ]; then return 0; fi
  maindir_ref_check "$r" || return 64
  printf '%s' "$r"
}


# Fixed prep prompt: fetch, clean check, re-run-aware branch check, return
# to BASE, safe-attach the main checkout to branch opencode/<ticket> from
# <explicit ref or auto-derived base> without moving any branch (never -B).
# Empty ref auto-derives BASE on the runner: refresh origin/HEAD
# (git remote set-head origin --auto), BASE is the origin/HEAD target with
# the refs/remotes/origin/ prefix stripped (short branch name, so
# git checkout BASE never detaches HEAD); fall back to the ticket branch's
# recorded base (git config branch.<branch>.opencodeBase); then dev if
# refs/remotes/origin/dev exists else main; verify refs/remotes/origin/BASE
# exists. Refuse a recorded-base mismatch like the local wrapper. Require a
# clean tree, then allow a re-run: a CLEAN branch that already exists on
# origin (refs/remotes/origin/<branch>) with the recorded base equal to BASE
# may proceed even with commits beyond BASE (fix-up build on the pushed
# branch); otherwise a branch with commits beyond BASE finishes blocked
# (reason=branch-has-commits). Then return to BASE before attaching (so a
# stale ticket branch cannot wedge the next run, and a blocked reply never
# leaves the checkout switched). Blocked when dirty, on a recorded-base
# mismatch, when the branch has unpushed commits beyond base, or when the
# BASE checkout fails (reason=wrong-branch). The reply carries the path on
# one line and the strict SABO_RESULT marker (branch=...) as its final
# line, so the local side can verify both. Never commit, never push.
maindir_prompt_of() {
  local ticket="${1:-}" ref="${2:-}"
  local branch base
  branch="$(maindir_branch_of "$ticket")" || return 64
  base="$(maindir_ref_of "$ref")" || return 64
  if [ -z "$base" ]; then
    printf '%s' "In the main checkout: fetch origin (git fetch --prune). Derive BASE: refresh origin/HEAD (git remote set-head origin --auto); BASE is the origin/HEAD target (refs/remotes/origin/HEAD) with the refs/remotes/origin/ prefix stripped (short branch name, so git checkout BASE never detaches HEAD); if missing, use the ticket branch recorded base (git config branch.$branch.opencodeBase); if still missing, use dev if refs/remotes/origin/dev exists else main; verify refs/remotes/origin/BASE exists, else finish with final line SABO_RESULT status=blocked reason=no-base (nothing after the final line). If branch $branch has a recorded base (git config branch.$branch.opencodeBase) that differs from BASE, do not edit anything and finish with final line SABO_RESULT status=blocked reason=wrong-base (nothing after the final line). Require a clean tree (git status --porcelain must be empty); if dirty, do not edit anything and finish with final line SABO_RESULT status=blocked reason=dirty (nothing after the final line). If branch $branch has commits not on BASE (git log BASE..$branch shows output), allow it only when refs/remotes/origin/$branch exists, any recorded base (git config branch.$branch.opencodeBase) equals BASE, and all branch commits are already on origin (git rev-list --count origin/$branch..$branch outputs 0) (clean re-run on the pushed branch: proceed to safe-attach below); otherwise do not edit anything and finish with final line SABO_RESULT status=blocked reason=branch-has-commits (nothing after the final line). If the current branch is not $branch, switch to BASE (git checkout BASE) since the tree is already verified clean and the branch is already verified free of unpushed commits; only finish with final line SABO_RESULT status=blocked reason=wrong-branch (nothing after the final line) if that checkout fails. Otherwise safe-attach without moving any branch (never -B): if on $branch proceed; else if $branch exists, check it out (git checkout $branch); else create it from BASE (git checkout -b $branch BASE) and record BASE (git config branch.$branch.opencodeBase BASE). Do not edit other files. Do not commit, push, merge, or tag; leave changes uncommitted. Reply with the absolute main checkout path on one line, then a final line exactly SABO_RESULT status=done branch=$branch sha=<full 40-character HEAD SHA from git rev-parse HEAD>; nothing after the final line. On any refusal above, the final line is instead SABO_RESULT status=blocked reason=<single-token-no-spaces>; nothing after it."
    return 0
  fi
  printf '%s' "In the main checkout: fetch origin (git fetch --prune). Require a clean tree (git status --porcelain must be empty); if dirty, do not edit anything and finish with final line SABO_RESULT status=blocked reason=dirty (nothing after the final line). If branch $branch has commits not on $base (git log $base..$branch shows output), allow it only when refs/remotes/origin/$branch exists, any recorded base (git config branch.$branch.opencodeBase) equals $base, and all branch commits are already on origin (git rev-list --count origin/$branch..$branch outputs 0) (clean re-run on the pushed branch: proceed to safe-attach below); otherwise do not edit anything and finish with final line SABO_RESULT status=blocked reason=branch-has-commits (nothing after the final line). If the current branch is not $branch, switch to $base (git checkout $base) since the tree is already verified clean and the branch is already verified free of unpushed commits; only finish with final line SABO_RESULT status=blocked reason=wrong-branch (nothing after the final line) if that checkout fails. Otherwise safe-attach without moving any branch (never -B): if on $branch proceed; else if $branch exists, check it out (git checkout $branch); else create it from $base (git checkout -b $branch $base) and record it (git config branch.$branch.opencodeBase $base). Do not edit other files. Do not commit, push, merge, or tag; leave changes uncommitted. Reply with the absolute main checkout path on one line, then a final line exactly SABO_RESULT status=done branch=$branch sha=<full 40-character HEAD SHA from git rev-parse HEAD>; nothing after the final line. On any refusal above, the final line is instead SABO_RESULT status=blocked reason=<single-token-no-spaces>; nothing after it."
}


# Newest /workspace/... path in the reply text, trailing punctuation and
# exactly one trailing slash stripped. The reply must carry the absolute
# main checkout path; takes the LAST match.
maindir_path_of_text() {
  local cand
  cand="$(close_lock_fds_in_child; workspace_path_of_text | tail -n 1 || true)"
  while true; do
    case "$cand" in
      */) cand="${cand%/}" ;;
      *) break ;;
    esac
  done
  printf '%s' "$cand"
}


# Newest opencode/<ticket> branch token in the reply text.
maindir_branch_of_text() {
  ( close_lock_fds_in_child; grep -oE 'opencode/[A-Za-z0-9._-]+' 2>/dev/null | tail -n 1 | sed -e 's/[.,;:]*$//' ) || true
}


# Verify the reported branch equals opencode/<ticket>.
maindir_verify_branch() {
  local ticket="${1:-}" reported="${2:-}"
  [ -n "$ticket" ] && [ -n "$reported" ] || { echo "remote-opencode-exec: maindir verify needs ticket and branch" >&2; return 64; }
  local want
  want="$(maindir_branch_of "$ticket")" || return 64
  if [ "$reported" = "$want" ]; then return 0; fi
  echo "remote-opencode-exec: maindir branch $reported != $want" >&2
  return 1
}


# Verify the reported main checkout path equals the clone dir exactly.
maindir_verify_path() {
  local clone="${1:-}" reported="${2:-}"
  [ -n "$clone" ] && [ -n "$reported" ] || { echo "remote-opencode-exec: maindir verify needs clone dir and main checkout path" >&2; return 64; }
  local want="$clone"
  while true; do
    case "$want" in
      */) want="${want%/}" ;;
      *) break ;;
    esac
  done
  if [ "$reported" = "$want" ]; then return 0; fi
  echo "remote-opencode-exec: maindir path $reported != $want" >&2
  return 1
}


# Session working diff via V2 /api/vcs/diff
# (location[directory] URL-encoded, mode=working). Prints the concatenated
# data[].patch unified diffs for local git apply. V1 /vcs/diff,
# /vcs/diff/raw, and mode=git are gone.
fetch_diff() {
  local dir="$1"
  auth_config | ( close_lock_fds_in_child; curl -sS --fail --max-time 30 -K - --get \
    --data-urlencode "location[directory]=$dir" --data "mode=working" "$BASE/api/vcs/diff" ) \
    | ( close_lock_fds_in_child; jq -r '.data[]? | .patch // empty' )
}


# Shared fetch body: create session at /workspace, set required model+variant,
# set agent build, prompt fetch-repo, wait, extract the /workspace/... path.
# Used by cmd_fetch and cmd_run (both pass an explicit model; missing exits 64
# upstream). Variant empty means omit.
do_fetch_repo() {
  local repo="$1" ref="${2:-}" model="${3:-}" variant="${4:-}"
  local prompt="Run fetch-repo $repo"
  [ -n "$ref" ] && prompt="$prompt $ref"
  prompt="$prompt and reply with the printed directory path on one line, then a final line exactly SABO_RESULT status=done branch=<current-branch> sha=<full 40-character HEAD SHA from git rev-parse HEAD>; nothing after the final line. If the fetch fails, the final line is instead SABO_RESULT status=blocked reason=<single-token-no-spaces>; nothing after it."
  check_prompt_for_secrets "$prompt" || return 64
  check_prompt_risk "$prompt" || return 64
  local sid msg path parsed pstatus
  sid="$(close_lock_fds_in_child; create_session "/workspace")"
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
  [ -n "$msg" ] || die "fetch: empty assistant reply (session $sid)" 1
  # Marker-gated (G6): fetch consumes the poll result, so status comes
  # only from the strict final line; no marker = transcript hard error.
  if ! parsed="$(require_final_result "$msg" "$sid" "$sid")"; then return 1; fi
  pstatus="$(result_value_of "$parsed" status || true)"
  if [ "$pstatus" = "blocked" ]; then
    printf '%s\n' "$msg" >&2
    echo "remote-opencode-exec: fetch: remote reports blocked ($(result_value_of "$parsed" reason || true)), session $sid" >&2
    return 2
  fi
  path="$(printf '%s' "$msg" | workspace_path_of_text)"
  [ -n "$path" ] || { printf '%s\n' "$msg" >&2; die "fetch: no /workspace path in reply (session $sid)" 1; }
  printf '%s %s' "$sid" "$path"
}


# Shared main-dir prep: session at the clone dir, fixed prep prompt, wait
# for COMPLETE, parse + verify the main checkout path AND the branch.
# Handles the already-attached case via the prompt: on the right branch
# proceed; when clean but on a stale ticket branch, return to BASE before
# attaching; dirty, recorded-base mismatch, BASE-checkout failure, or diverged
# branch finishes with a blocked SABO_RESULT marker (no edits, abort here).
# Returns "<sid> <main-dir>" on stdout.
do_prepare_maindir() {
  local clone_dir="$1" ticket="${2:-}" ref="${3:-}" model="${4:-}" variant="${5:-}"
  maindir_branch_of "$ticket" >/dev/null || return 64
  maindir_ref_check "$ref" >/dev/null || return 64
  local prompt sid msg path branch parsed pstatus
  prompt="$(maindir_prompt_of "$ticket" "$ref")" || return 64
  check_prompt_for_secrets "$prompt" || return 64
  check_prompt_risk "$prompt" || return 64
  sid="$(close_lock_fds_in_child; create_session "$clone_dir")"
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
  [ -n "$msg" ] || die "maindir: empty assistant reply (session $sid)" 1
  # Marker-gated (G6): status and branch come only from the strict final
  # line; prose mentioning blocked elsewhere is ignored. The path still
  # comes from the reply body and is verified exactly as before.
  if ! parsed="$(require_final_result "$msg" "$ticket" "$sid")"; then return 1; fi
  pstatus="$(result_value_of "$parsed" status || true)"
  if [ "$pstatus" = "blocked" ]; then
    printf '%s\n' "$msg" >&2
    echo "remote-opencode-exec: maindir: remote reports blocked ($(result_value_of "$parsed" reason || true)), no edits made (session $sid)" >&2
    return 2
  fi
  path="$(printf '%s' "$msg" | maindir_path_of_text)"
  [ -n "$path" ] || { printf '%s\n' "$msg" >&2; die "maindir: no main checkout path in reply (session $sid)" 1; }
  branch="$(result_value_of "$parsed" branch || true)"
  [ -n "$branch" ] || { printf '%s\n' "$msg" >&2; die "maindir: no branch in reply (session $sid)" 1; }
  maindir_verify_path "$clone_dir" "$path" || die "maindir: path verification failed (session $sid)" 1
  maindir_verify_branch "$ticket" "$branch" || die "maindir: branch verification failed (session $sid)" 1
  printf '%s %s' "$sid" "$path"
}


# Shared fetch + mandatory main-dir prep. Prints "<sid> <dir>" where sid is
# the last session created (prep session) and dir is the main checkout dir.
# Returns 2 when blocked, otherwise the wait code. Logging stays with the caller.
fetch_prep_dir_of() {
  local repo="$1" ref="$2" ticket="$3" model="$4" variant="$5"
  local out fetch_code=0
  out="$(close_lock_fds_in_child; do_fetch_repo "$repo" "$ref" "$model" "$variant")" || fetch_code=$?
  [ "$fetch_code" -eq 0 ] || return "$fetch_code"
  local wout prep_code=0
  wout="$(close_lock_fds_in_child; do_prepare_maindir "${out#* }" "$ticket" "$ref" "$model" "$variant")" || prep_code=$?
  [ "$prep_code" -eq 0 ] || return "$prep_code"
  printf '%s' "$wout"
}


cmd_health() {
  load_password
  need_cmd curl
  if api_get "/api/session" >/dev/null 2>&1; then
    echo "ok $BASE"
  else
    echo "remote-opencode-exec: health failed: unreachable or unauthorized: $BASE" >&2
    exit 1
  fi
}


cmd_fetch() {
  [ "$#" -ge 1 ] || { usage >&2; exit 64; }
  local repo="$1"; shift
  REMOTE_LOG_REPO="$repo"
  REMOTE_CONFIRM_REPO="$repo"
  local ref="" model="${OPENCODE_RUNNER_MODEL:-}" variant_flag=""
  # Optional ref: next positional that does not start with '-'.
  if [ "$#" -ge 1 ]; then
    case "$1" in
      -*) ;;
      *) ref="$1"; shift ;;
    esac
  fi
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --model) model="${2:?--model needs a value}"; shift 2 ;;
      --model=*) model="${1#--model=}"; shift ;;
      --variant) variant_flag="${2:?--variant needs a value}"; shift 2 ;;
      --variant=*) variant_flag="${1#--variant=}"; shift ;;
      --owner-confirmation) REMOTE_OWNER_CONFIRMATION="${2:?--owner-confirmation needs a value}"; shift 2 ;;
      --owner-confirmation=*) REMOTE_OWNER_CONFIRMATION="${1#--owner-confirmation=}"; shift ;;
      -h|--help) usage; exit 0 ;;
      -*) echo "remote-opencode-exec: unknown flag $1" >&2; exit 64 ;;
      *) echo "remote-opencode-exec: unexpected arg $1" >&2; exit 64 ;;
    esac
  done
  case "$repo" in
    */*) ;;
    *) die "fetch needs <owner/repo>" 64 ;;
  esac
  [ -n "$model" ] || { echo "remote-opencode-exec: fetch needs --model providerID/id (or OPENCODE_RUNNER_MODEL)" >&2; exit 64; }
  case "$model" in
    */*) ;;
    *) echo "remote-opencode-exec: --model needs providerID/id (got '$model')" >&2; exit 64 ;;
  esac
  check_model_allowed "$model" || exit 64
  # S4: fetch has no ticket/brief to bind a confirmation to (the hash
  # binds ticket + raw brief text, scripts/owner-confirm.sh), so a
  # supplied --owner-confirmation can never satisfy verification here.
  if [ -n "$REMOTE_OWNER_CONFIRMATION" ]; then
    echo "remote-opencode-exec: refusing --owner-confirmation on fetch: no ticket/brief to bind (confirmation binds configured owner + ticket + brief sha256; use run)" >&2
    exit 64
  fi
  local variant
  variant="$(resolve_variant "$variant_flag" "")"
  check_prompt_for_secrets "Run fetch-repo $repo $ref and reply with printed directory" || exit 64
  check_prompt_risk "Run fetch-repo $repo $ref and reply with printed directory" || exit 64
  remote_max_concurrent >/dev/null || exit 64
  acquire_repo_lock "$repo"
  acquire_remote_slot
  load_password
  need_cmd curl; need_cmd jq; need_cmd flock
  local path sid out fetch_code=0
  out="$(close_lock_fds_in_child; do_fetch_repo "$repo" "$ref" "$model" "$variant")" || fetch_code=$?
  if [ "$fetch_code" -eq 2 ]; then
    log_dispatch "fetch" "build" "$model" "$variant" "$repo" "fetch" "blocked"
    exit 2
  elif [ "$fetch_code" -ne 0 ]; then
    log_dispatch "fetch" "build" "$model" "$variant" "$repo" "fetch" "timeout"
    exit "$fetch_code"
  fi
  sid="${out%% *}"; path="${out#* }"
  printf '%s\n' "$path"
  log_dispatch "fetch" "build" "$model" "$variant" "$repo" "fetch" ""
  write_last_run "$repo" "$sid" "fetch" "build" "$model" "$variant" "$path" "fetch"
}


cmd_review_handoff() {
  [ "$#" -ge 2 ] || { echo "remote-opencode-exec: review-handoff needs <session-id> <directory>" >&2; exit 64; }
  local sid="$1" dir="$2"
  [ -n "$sid" ] || { echo "remote-opencode-exec: review-handoff needs <session-id>" >&2; exit 64; }
  # Accept a /workspace/... main checkout dir; strip one trailing slash.
  dir="${dir%/}"
  [ -n "$dir" ] || { echo "remote-opencode-exec: review-handoff needs <directory>" >&2; exit 64; }
  case "$dir" in
    /workspace/*) ;;
    *) echo "remote-opencode-exec: review-handoff directory must be a /workspace/... path (got '$dir')" >&2; exit 64 ;;
  esac
  load_password
  need_cmd curl; need_cmd jq
  local msg raw
  msg="$(close_lock_fds_in_child; api_get "/api/session/$sid/message?order=desc&limit=10" | last_assistant_text)"
  [ -n "$msg" ] || die "review-handoff: empty assistant reply (session $sid)" 1
  printf '=== final (session %s) ===\n%s\n' "$sid" "$msg"
  if raw="$(fetch_diff "$dir" 2>/dev/null)"; then
    printf '\n=== diff (session %s) ===\n%s\n' "$sid" "$raw"
  else
    # Fail closed (productize review fix4): the final reply above is
    # printed first for diagnosis, but a handoff without its diff is not
    # a success - exit nonzero naming session+dir and do NOT print the
    # local-apply template as if handing off a usable diff.
    echo "remote-opencode-exec: diff unavailable for $dir (session $sid)" >&2
    return 1
  fi
  cat <<EOF

--- local apply (run these yourself; this command never applies/merges) ---
git apply -p1 <<'DIFF'
# (paste the diff above here)
DIFF
--- local review (read-only plan agent) ---
scripts/opencode-exec.sh --lane review --ticket <short> --dir <main-dir> --task-class review -- "review session $sid in $dir"
EOF
}
