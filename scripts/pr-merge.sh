#!/bin/sh
# Merge a PR via the agent token after stamping the reviewer into the footer.
# Usage: pr-merge.sh <owner/repo> <pr-number> [--reviewer-agent <a> --reviewer-model <m>] [--expect-head <sha>]
# Fail closed: refuses when the body lacks "## Agents & models", the Builder
# line is empty/unknown, a dsh/orchestrator Builder PR touches files outside
# the brain-markdown allowlist (or its file list cannot be fetched), the
# Role line is unknown or the PR touches files outside the role scope
# (.opencode-scope.json; designer/tester fail closed without it; build needs
# an audit-confirmed test-bug verdict to touch build_forbidden paths), or the
# base is production or not in PR_MERGE_ALLOWED_BASES (default dev). Records the reviewer
# (default from opencode/models/review.json) via gh pr edit, then merges with
# gh-agent pr merge --merge and prints the merge commit. Never tags.
set -eu

_SCRIPT="${BASH_SOURCE:-$0}"
ROOT="$(cd "$(dirname "$_SCRIPT")" && pwd)"
# shellcheck disable=SC1091
. "$ROOT/brain-builder-scope.sh"
# shellcheck disable=SC1091
. "$ROOT/role-scope.sh"
ROOT_REPO="$(cd "$ROOT/.." && pwd -P)"
GH_AGENT_BIN="${GH_AGENT:-$ROOT/gh-agent.sh}"
REVIEW_JSON="${REVIEW_JSON_FILE:-$ROOT/../opencode/models/review.json}"

review_field() { # <field>: read one string field from the review lane file
  sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$REVIEW_JSON" | head -n 1
}

footer_value_of() { # <label>: print the "- <label>: <value>" line inside the "## Agents & models" section
  awk -v label="$1" '
    /^## Agents & models/ { infooter=1; next }
    infooter && /^## / { exit }
    infooter && index($0, "- " label ":") == 1 {
      sub("^- " label ":[[:space:]]*", "")
      sub(/[[:space:]]+$/, "")
      print
      exit
    }
  ' || true
}

pr_files_of() { # <repo> <pr>: changed paths (filename + previous_filename for renames/copies), one per line
  # per_page=100 + --paginate fetches ALL pages (API caps at 3000 files).
  # Newline/CR inside a path is refused BEFORE newline-splitting: jq errors
  # (non-zero exit) instead of emitting a split-ambiguous list; callers fail
  # closed on that error.
  "$GH_AGENT_BIN" api "repos/$1/pulls/$2/files?per_page=100" --paginate --jq '.[] | .filename, (.previous_filename // empty) | if test("\n|\r") then error("newline-or-cr-in-path") else . end'
}

pr_head_sha_of() { # <repo> <pr>: head commit SHA (race guard for --match-head-commit)
  "$GH_AGENT_BIN" api "repos/$1/pulls/$2" --jq .head.sha
}

pr_base_oid_of() { # <repo> <pr>: base commit SHA (config pinned to reviewed base)
  "$GH_AGENT_BIN" pr view "$2" --repo "$1" --json baseRefOid --jq .baseRefOid
}

pr_tree_of() { # <repo> <sha>: "<mode> <path>" per head-tree entry (recursive)
  "$GH_AGENT_BIN" api "repos/$1/git/trees/$2?recursive=1" --paginate --jq '.tree[] | if (.path | test("\n|\r")) then error("newline-or-cr-in-tree-path") else "\(.mode) \(.path)" end'
}

pr_tree_truncated() { # <repo> <sha>: prints "true"/"false" (fail closed when true/unfetchable for dsh)
  "$GH_AGENT_BIN" api "repos/$1/git/trees/$2?recursive=1" --jq .truncated
}

dsh_api_scope_check() { # <repo> <pr> [head-sha]: 0 when every changed path is allowlisted brain markdown + regular file
  _m_repo="$1"; _m_pr="$2"; _m_given_sha="${3:-}"
  if ! _m_files="$(pr_files_of "$_m_repo" "$_m_pr")"; then
    echo "pr-merge: $_m_repo#$_m_pr dsh/orchestrator builder: cannot list changed files, refusing (fail closed)" >&2
    return 1
  fi
  if [ -z "$_m_files" ]; then
    echo "pr-merge: $_m_repo#$_m_pr dsh/orchestrator builder refused: empty file list (fail closed)" >&2
    return 1
  fi
  # CR survives newline-splitting, so refuse it here before scope matching
  # (newline is already refused inside pr_files_of via the jq error guard).
  _m_cr="$(printf '\r')"
  case "$_m_files" in *"$_m_cr"*)
    echo "pr-merge: $_m_repo#$_m_pr dsh/orchestrator builder refused: CR in path (fail closed)" >&2
    return 1 ;; esac
  _m_count="$(printf '%s\n' "$_m_files" | grep -c . || true)"
  if [ "$_m_count" -ge 3000 ]; then
    echo "pr-merge: $_m_repo#$_m_pr dsh/orchestrator builder refused: file list may be truncated (${_m_count} files, cap 3000, fail closed)" >&2
    return 1
  fi
  # brain_scope_offenders always exits 0, so this assignment never trips set -e;
  # the message below ALWAYS prints when offenders are non-empty.
  _m_off="$(printf '%s\n' "$_m_files" | brain_scope_offenders)"
  if [ -n "$_m_off" ]; then
    echo "pr-merge: $_m_repo#$_m_pr dsh/orchestrator builder refused: out-of-scope files: $(printf '%s' "$_m_off" | tr '\n' ' ')" >&2
    return 1
  fi
  if [ -n "$_m_given_sha" ]; then
    _m_sha="$_m_given_sha"
  elif ! _m_sha="$(pr_head_sha_of "$_m_repo" "$_m_pr")"; then
    echo "pr-merge: $_m_repo#$_m_pr dsh/orchestrator builder: cannot fetch head SHA, refusing (fail closed)" >&2
    return 1
  fi
  if [ -z "$_m_sha" ]; then
    echo "pr-merge: $_m_repo#$_m_pr dsh/orchestrator builder refused: empty head SHA (fail closed)" >&2
    return 1
  fi
  if ! _m_trunc="$(pr_tree_truncated "$_m_repo" "$_m_sha")"; then
    echo "pr-merge: $_m_repo#$_m_pr dsh/orchestrator builder: cannot verify head tree, refusing (fail closed)" >&2
    return 1
  fi
  case "$_m_trunc" in true*) echo "pr-merge: $_m_repo#$_m_pr dsh/orchestrator builder refused: head tree truncated (fail closed)" >&2; return 1;; esac
  if ! _m_tree="$(pr_tree_of "$_m_repo" "$_m_sha")"; then
    echo "pr-merge: $_m_repo#$_m_pr dsh/orchestrator builder: cannot list head tree, refusing (fail closed)" >&2
    return 1
  fi
  # Any changed path present in the head tree must be a regular file;
  # missing entries (deleted / rename sources) skip. Symlink 120000 and
  # submodule 160000 are refused.
  _m_mode_bad="$(printf '%s\n' "$_m_files" | while IFS= read -r _m_f || [ -n "${_m_f:-}" ]; do
    [ -z "${_m_f:-}" ] && continue
    _m_hit="$(tree_entry_mode "$_m_tree" "$_m_f")"
    [ -z "${_m_hit:-}" ] && continue
    brain_mode_allowed "$_m_hit" || printf '%s\n' "$_m_f"
  done)"
  if [ -n "$_m_mode_bad" ]; then
    echo "pr-merge: $_m_repo#$_m_pr dsh/orchestrator builder refused: non-regular file modes: $(printf '%s' "$_m_mode_bad" | tr '\n' ' ')" >&2
    return 1
  fi
  return 0
}

role_api_scope_check() { # <repo> <pr> <role> <ticket> [base]: 0 clean, 1 violation
  _ra_repo="$1"; _ra_pr="$2"; _ra_role="$3"; _ra_ticket="$4"; _ra_base="${5:-}"
  _ra_cfg=""; _ra_tmpcfg=""
  if role_scope_test_overrides_ok && [ -n "${ROLE_SCOPE_CONFIG:-}" ]; then
    _ra_cfg="$ROLE_SCOPE_CONFIG"
  else
    # Per-repo BASE-ref config (never platform root, never PR head), so a
    # fork gate cannot be bypassed by the template's platform config.
    _ra_tmpcfg="$(mktemp)" || {
      echo "pr-merge: $_ra_repo#$_ra_pr role $_ra_role: cannot resolve base config, refusing (fail closed)" >&2; return 1; }
    if [ -n "$_ra_base" ] && role_config_from_api "$GH_AGENT_BIN" "$_ra_repo" "$_ra_base" "$_ra_tmpcfg"; then
      _ra_cfg="$_ra_tmpcfg"
    else
      rm -f "$_ra_tmpcfg"
      echo "pr-merge: $_ra_repo#$_ra_pr role $_ra_role: cannot fetch base .opencode-scope.json (ref=$_ra_base), refusing (fail closed)" >&2
      return 1
    fi
  fi
  if ! _ra_files="$(pr_files_of "$_ra_repo" "$_ra_pr")"; then
    echo "pr-merge: $_ra_repo#$_ra_pr role $_ra_role: cannot list changed files, refusing (fail closed)" >&2
    [ -z "$_ra_tmpcfg" ] || rm -f "$_ra_tmpcfg"; return 1
  fi
  if [ -z "$_ra_files" ]; then
    echo "pr-merge: $_ra_repo#$_ra_pr role $_ra_role: empty file list, refusing (fail closed)" >&2
    [ -z "$_ra_tmpcfg" ] || rm -f "$_ra_tmpcfg"; return 1
  fi
  _ra_cr="$(printf '\r')"
  case "$_ra_files" in *"$_ra_cr"*)
    echo "pr-merge: $_ra_repo#$_ra_pr role $_ra_role: CR in path, refusing (fail closed)" >&2
    [ -z "$_ra_tmpcfg" ] || rm -f "$_ra_tmpcfg"; return 1 ;; esac
  _ra_count="$(printf '%s\n' "$_ra_files" | grep -c . || true)"
  if [ "$_ra_count" -ge 3000 ]; then
    echo "pr-merge: $_ra_repo#$_ra_pr role $_ra_role: file list may be truncated (cap 3000), refusing (fail closed)" >&2
    [ -z "$_ra_tmpcfg" ] || rm -f "$_ra_tmpcfg"; return 1
  fi
  _ra_verdicts="$(verdict_file_default "$(role_state_dir "$ROOT_REPO/.opencode-exec")")"
  _ra_off="$(printf '%s\n' "$_ra_files" | role_scope_offenders "$_ra_cfg" "$_ra_role" "$_ra_ticket" "$_ra_verdicts")"
  [ -z "$_ra_tmpcfg" ] || rm -f "$_ra_tmpcfg"
  if [ -n "$_ra_off" ]; then
    echo "pr-merge: $_ra_repo#$_ra_pr role $_ra_role refused: out-of-scope files: $(printf '%s' "$_ra_off" | tr '\n' ' ')" >&2
    return 1
  fi
  # Non-regular modes refused for every role (symlink/gitlink smuggling).
  if ! _ra_sha="$(pr_head_sha_of "$_ra_repo" "$_ra_pr")" || [ -z "$_ra_sha" ]; then
    echo "pr-merge: $_ra_repo#$_ra_pr role $_ra_role: cannot fetch head SHA, refusing (fail closed)" >&2
    return 1
  fi
  if ! _ra_trunc="$(pr_tree_truncated "$_ra_repo" "$_ra_sha")"; then
    echo "pr-merge: $_ra_repo#$_ra_pr role $_ra_role: cannot verify head tree, refusing (fail closed)" >&2
    return 1
  fi
  case "$_ra_trunc" in true*) echo "pr-merge: $_ra_repo#$_ra_pr role $_ra_role refused: head tree truncated (fail closed)" >&2; return 1;; esac
  if ! _ra_tree="$(pr_tree_of "$_ra_repo" "$_ra_sha")"; then
    echo "pr-merge: $_ra_repo#$_ra_pr role $_ra_role: cannot list head tree, refusing (fail closed)" >&2
    return 1
  fi
  _ra_mode_bad="$(printf '%s\n' "$_ra_files" | while IFS= read -r _ra_f || [ -n "${_ra_f:-}" ]; do
    [ -z "${_ra_f:-}" ] && continue
    _ra_hit="$(tree_entry_mode "$_ra_tree" "$_ra_f")"
    [ -z "${_ra_hit:-}" ] && continue
    brain_mode_allowed "$_ra_hit" || printf '%s\n' "$_ra_f"
  done)"
  if [ -n "$_ra_mode_bad" ]; then
    echo "pr-merge: $_ra_repo#$_ra_pr role $_ra_role refused: non-regular file modes: $(printf '%s' "$_ra_mode_bad" | tr '\n' ' ')" >&2
    return 1
  fi
  return 0
}

replace_reviewer() { # <new-reviewer>: swap the "- Reviewer:" line (stdin -> stdout)
  awk -v r="$1" '
    !done && $0 ~ /^- Reviewer:/ { print "- Reviewer: " r; done=1; next }
    { print }
    END { if (!done) print "- Reviewer: " r }
  '
}

merge_log_file() {
  printf '%s/dispatch-log.tsv' "$(role_state_dir "$ROOT_REPO/.opencode-exec")"
}

log_has_review_ticket() { # <ticket>: true when dispatch-log has a lane=review row for ticket
  LOG="$(merge_log_file)"
  [ -f "$LOG" ] || return 1
  [ -n "${1:-}" ] || return 1
  awk -F'\t' -v t="$1" '
    NR==1 && $1=="ts_epoch" { next }
    $3=="review" && $7==t { found=1 }
    END { exit !found }
  ' "$LOG"
}

model_family() { # <model>: lowercase family prefix after provider (claude, muse, gemini, deepseek, ...)
  m="${1##*/}"
  m="$(printf '%s' "$m" | tr 'A-Z' 'a-z')"
  case "$m" in
    *"-"*) printf '%s' "${m%%-*}" ;;
    *) printf '%s' "$m" ;;
  esac
}

main_pr_merge() {
  REPO=""; PR=""; R_AGENT=""; R_MODEL=""; EXPECT_HEAD=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --reviewer-agent) [ $# -ge 2 ] || { echo "pr-merge: --reviewer-agent needs a value" >&2; return 64; }; R_AGENT="$2"; shift 2 ;;
      --reviewer-model) [ $# -ge 2 ] || { echo "pr-merge: --reviewer-model needs a value" >&2; return 64; }; R_MODEL="$2"; shift 2 ;;
      --expect-head) [ $# -ge 2 ] || { echo "pr-merge: --expect-head needs a value" >&2; return 64; }; EXPECT_HEAD="$2"; shift 2 ;;
      -h|--help) echo "usage: pr-merge.sh <owner/repo> <pr-number> [--reviewer-agent <a> --reviewer-model <m>] [--expect-head <sha>]"; return 0 ;;
      --*) echo "pr-merge: unknown arg $1" >&2; return 64 ;;
      *)
        if [ -z "$REPO" ]; then REPO="$1";
        elif [ -z "$PR" ]; then PR="$1";
        else echo "pr-merge: unknown arg $1" >&2; return 64; fi
        shift ;;
    esac
  done
  if [ -z "$REPO" ] || [ -z "$PR" ]; then
    echo "pr-merge: usage: pr-merge.sh <owner/repo> <pr-number> [--reviewer-agent <a> --reviewer-model <m>]" >&2
    return 64
  fi
  case "$PR" in
    *[!0-9]*|"") echo "pr-merge: pr-number must be numeric (got: $PR)" >&2; return 64 ;;
  esac

  BODY="$("$GH_AGENT_BIN" pr view "$PR" --repo "$REPO" --json body --jq .body)" || return $?
  BASE="$("$GH_AGENT_BIN" pr view "$PR" --repo "$REPO" --json baseRefName --jq .baseRefName)" || return $?
  BASEOID="$(pr_base_oid_of "$REPO" "$PR")" || return $?
  if [ -z "$BASEOID" ]; then
    echo "pr-merge: $REPO#$PR cannot resolve baseRefOid, refusing (fail closed)" >&2
    return 1
  fi
  HEAD_SHA="$("$GH_AGENT_BIN" pr view "$PR" --repo "$REPO" --json headRefOid --jq .headRefOid)" || return $?
  if [ -z "$HEAD_SHA" ]; then
    echo "pr-merge: $REPO#$PR cannot resolve head SHA, refusing (fail closed)" >&2
    return 1
  fi
  if [ -n "$EXPECT_HEAD" ] && [ "$EXPECT_HEAD" != "$HEAD_SHA" ]; then
    echo "pr-merge: $REPO#$PR head moved since scan (expected $EXPECT_HEAD, now $HEAD_SHA), refusing (fail closed)" >&2
    return 1
  fi
  if [ "$BASE" = "production" ]; then
    echo "pr-merge: refusing to merge production-base PR $REPO#$PR" >&2
    return 64
  fi
  ALLOWED_BASES="${PR_MERGE_ALLOWED_BASES:-dev}"
  case ",${ALLOWED_BASES}," in
    *",${BASE},"*) ;;
    *) echo "pr-merge: refusing to merge base '$BASE' (allowed: $ALLOWED_BASES; set PR_MERGE_ALLOWED_BASES to override)" >&2; return 64 ;;
  esac
  case "$BODY" in
    *"## Agents & models"*) ;;
    *) echo "pr-merge: $REPO#$PR body lacks '## Agents & models' footer" >&2; return 1 ;;
  esac
  if printf '%s' "$BODY" | footer_has_duplicates; then
    echo "pr-merge: $REPO#$PR has duplicate Builder/Role/Ticket/Reviewer footer lines, refusing (fail closed)" >&2
    return 1
  fi
  BUILDER="$(printf '%s' "$BODY" | footer_value_of Builder)"
  if ! builder_ok "$BUILDER"; then
    echo "pr-merge: $REPO#$PR has empty/unknown Builder line: '$BUILDER'" >&2
    return 1
  fi
  if builder_is_dsh "$BUILDER"; then
    dsh_api_scope_check "$REPO" "$PR" "$HEAD_SHA" || return 1
  fi
  TICKET="$(printf '%s' "$BODY" | footer_value_of Ticket)"
  ROLE="$(printf '%s' "$BODY" | footer_value_of Role)"
  if [ -z "$ROLE" ]; then
    echo "pr-merge: $REPO#$PR lacks a Role line, refusing (fail closed; PRs created after the gate must stamp '- Role:')" >&2
    return 1
  fi
  if ! role_name_ok "$ROLE"; then
    echo "pr-merge: $REPO#$PR has unknown Role line: '$ROLE'" >&2
    return 1
  fi
  if ! log_has_ticket_row "$(merge_log_file)" "$TICKET"; then
    echo "pr-merge: $REPO#$PR Ticket '$TICKET' not in dispatch-log.tsv, refusing (fail closed)" >&2
    return 1
  fi
  if [ "$ROLE" = "build" ]; then
    # Build needs an actual build-lane dispatch for the ticket; an
    # audits/review/smoke row alone does not prove build provenance.
    if ! log_has_role_lane "$(merge_log_file)" "$TICKET" "build"; then
      echo "pr-merge: $REPO#$PR Role 'build' has no build-lane dispatch for ticket '$TICKET' in dispatch-log.tsv, refusing (fail closed)" >&2
      return 1
    fi
  else
    if ! log_latest_role_lane_ok "$(merge_log_file)" "$TICKET" "$ROLE"; then
      echo "pr-merge: $REPO#$PR Role '$ROLE' is not the latest builder-lane dispatch for ticket '$TICKET' in dispatch-log.tsv, refusing (fail closed)" >&2
      return 1
    fi
  fi
  role_api_scope_check "$REPO" "$PR" "$ROLE" "$TICKET" "$BASEOID" || return 1

  if [ -z "$R_AGENT" ] || [ -z "$R_MODEL" ]; then
    [ -f "$REVIEW_JSON" ] || { echo "pr-merge: missing $REVIEW_JSON" >&2; return 1; }
    [ -n "$R_AGENT" ] || R_AGENT="$(review_field agent)"
    [ -n "$R_MODEL" ] || R_MODEL="$(review_field model)"
  fi
  if [ -z "$R_AGENT" ] || [ -z "$R_MODEL" ]; then
    echo "pr-merge: reviewer agent/model unresolved" >&2
    return 1
  fi
  # Explicit --reviewer-* only names the reviewer; it never substitutes for
  # review-lane dispatch evidence. The review lane runs the read-only plan
  # agent, so any other agent name is a forged stamp.
  if [ "$R_AGENT" != "plan" ]; then
    echo "pr-merge: reviewer agent '$R_AGENT' refused: review lane agent must be 'plan'" >&2
    return 1
  fi
  if ! log_has_review_ticket "$TICKET"; then
    echo "pr-merge: refusing to stamp reviewer without review evidence for ticket '$TICKET' in dispatch-log.tsv (lane review)" >&2
    return 1
  fi
  BUILDER_MODEL="${BUILDER##* / }"
  BF="$(model_family "$BUILDER_MODEL")"
  RF="$(model_family "$R_MODEL")"
  if [ -n "$BF" ] && [ "$BF" = "$RF" ]; then
    echo "pr-merge: reviewer model family '$RF' must differ from builder family '$BF' (ADR-005)" >&2
    return 1
  fi
  REVIEWER="opencode / $R_AGENT / $R_MODEL"

  CURRENT="$(printf '%s' "$BODY" | footer_value_of Reviewer)"
  if [ "$CURRENT" != "$REVIEWER" ]; then
    NEWBODY="$(printf '%s\n' "$BODY" | replace_reviewer "$REVIEWER")"
    "$GH_AGENT_BIN" pr edit "$PR" --repo "$REPO" --body "$NEWBODY" || return $?
  fi
  # Race guard: only merge the reviewed head SHA.
  "$GH_AGENT_BIN" pr merge "$PR" --repo "$REPO" --merge --match-head-commit "$HEAD_SHA" || return $?
  "$GH_AGENT_BIN" pr view "$PR" --repo "$REPO" --json mergeCommit --jq .mergeCommit.oid || return $?
}

# Skip main when sourced (tests source this file for its functions).
if [ "${BASH_SOURCE-$0}" = "$0" ]; then
  main_pr_merge "$@"
fi
