#!/bin/sh
# Read-only PR footer provenance check.
# Usage: check-pr-provenance.sh [--last N] <owner/repo> [pr-number]
# Exit 0 when every checked PR has the footer, a lane-label builder
# (opencode / <agent> / <model>) or a path-scoped dsh builder
# (dsh / orchestrator / <model>, valid only when every changed PR file is
# allowlisted brain markdown; an unfetchable file list is a violation),
# a role line (build|designer|tester, absent is a violation) whose
# path scope check passes against the repo's BASE-ref .opencode-scope.json
# (every role fails closed without it; build needs an audit-confirmed
# test-bug verdict to touch build_forbidden paths),
# a ticket matching a dispatch-log.tsv row,
# and a reviewer that is not "none yet". Otherwise one VIOLATION line per
# problem and exit 1. Exit 2 on usage/infra errors (gh failure, no log).
set -eu

_SCRIPT="${BASH_SOURCE:-$0}"
ROOT="$(cd "$(dirname "$_SCRIPT")" && pwd)"
# shellcheck disable=SC1091
. "$ROOT/brain-builder-scope.sh"
# shellcheck disable=SC1091
. "$ROOT/role-scope.sh"
ROOT_REPO="$(cd "$ROOT/.." && pwd -P)"
GH_AGENT_BIN="${GH_AGENT:-$ROOT/gh-agent.sh}"

log_file() {
  printf '%s/dispatch-log.tsv' "$(role_state_dir "$ROOT_REPO/.opencode-exec")"
}

pr_body_of() { # <repo> <pr>
  "$GH_AGENT_BIN" pr view "$2" --repo "$1" --json body --jq .body
}

pr_base_of() { # <repo> <pr> (baseRefOid pins the config to the reviewed base)
  "$GH_AGENT_BIN" pr view "$2" --repo "$1" --json baseRefOid --jq .baseRefOid
}

list_merged() { # <repo> <n>
  "$GH_AGENT_BIN" pr list --repo "$1" --state merged --limit "$2" --json number --jq '.[].number'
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

pr_head_sha_of() { # <repo> <pr>: head commit SHA
  "$GH_AGENT_BIN" api "repos/$1/pulls/$2" --jq .head.sha
}

pr_tree_of() { # <repo> <sha>: "<mode> <path>" per head-tree entry (recursive)
  "$GH_AGENT_BIN" api "repos/$1/git/trees/$2?recursive=1" --paginate --jq '.tree[] | if (.path | test("\n|\r")) then error("newline-or-cr-in-tree-path") else "\(.mode) \(.path)" end'
}

pr_tree_truncated() { # <repo> <sha>: prints "true"/"false"
  "$GH_AGENT_BIN" api "repos/$1/git/trees/$2?recursive=1" --jq .truncated
}

dsh_scope_violation() { # <repo> <pr>: print VIOLATION lines for dsh scope failures, 0 clean / 1 violation
  _c_repo="$1"; _c_pr="$2"
  if ! _c_files="$(pr_files_of "$_c_repo" "$_c_pr")"; then
    printf 'VIOLATION %s#%s brain-scope-unverified: cannot list changed files\n' "$_c_repo" "$_c_pr"
    return 1
  fi
  if [ -z "$_c_files" ]; then
    printf 'VIOLATION %s#%s brain-scope-unverified: empty file list (fail closed)\n' "$_c_repo" "$_c_pr"
    return 1
  fi
  # CR survives newline-splitting, so refuse it here before scope matching
  # (newline is already refused inside pr_files_of via the jq error guard).
  _c_cr="$(printf '\r')"
  case "$_c_files" in *"$_c_cr"*)
    printf 'VIOLATION %s#%s brain-scope: CR in path (fail closed)\n' "$_c_repo" "$_c_pr"
    return 1 ;; esac
  _c_count="$(printf '%s\n' "$_c_files" | grep -c . || true)"
  if [ "$_c_count" -ge 3000 ]; then
    printf 'VIOLATION %s#%s brain-scope-unverified: file list may be truncated (%s files, cap 3000, fail closed)\n' "$_c_repo" "$_c_pr" "$_c_count"
    return 1
  fi
  # brain_scope_offenders always exits 0, so this assignment never trips set -e;
  # the VIOLATION line below ALWAYS prints when offenders are non-empty.
  _c_off="$(printf '%s\n' "$_c_files" | brain_scope_offenders)"
  if [ -n "$_c_off" ]; then
    printf "VIOLATION %s#%s brain-scope: out-of-scope files: %s\n" "$_c_repo" "$_c_pr" "$(printf '%s' "$_c_off" | tr '\n' ' ')"
    return 1
  fi
  if ! _c_sha="$(pr_head_sha_of "$_c_repo" "$_c_pr")"; then
    printf 'VIOLATION %s#%s brain-scope-unverified: cannot fetch head SHA\n' "$_c_repo" "$_c_pr"
    return 1
  fi
  if [ -z "$_c_sha" ]; then
    printf 'VIOLATION %s#%s brain-scope-unverified: empty head SHA (fail closed)\n' "$_c_repo" "$_c_pr"
    return 1
  fi
  if ! _c_trunc="$(pr_tree_truncated "$_c_repo" "$_c_sha")"; then
    printf 'VIOLATION %s#%s brain-scope-unverified: cannot verify head tree\n' "$_c_repo" "$_c_pr"
    return 1
  fi
  case "$_c_trunc" in true*) printf 'VIOLATION %s#%s brain-scope-unverified: head tree truncated (fail closed)\n' "$_c_repo" "$_c_pr"; return 1;; esac
  if ! _c_tree="$(pr_tree_of "$_c_repo" "$_c_sha")"; then
    printf 'VIOLATION %s#%s brain-scope-unverified: cannot list head tree\n' "$_c_repo" "$_c_pr"
    return 1
  fi
  _c_mode_bad="$(printf '%s\n' "$_c_files" | while IFS= read -r _c_f || [ -n "${_c_f:-}" ]; do
    [ -z "${_c_f:-}" ] && continue
    _c_hit="$(tree_entry_mode "$_c_tree" "$_c_f")"
    [ -z "${_c_hit:-}" ] && continue
    brain_mode_allowed "$_c_hit" || printf '%s\n' "$_c_f"
  done)"
  if [ -n "$_c_mode_bad" ]; then
    printf "VIOLATION %s#%s brain-scope: non-regular file modes: %s\n" "$_c_repo" "$_c_pr" "$(printf '%s' "$_c_mode_bad" | tr '\n' ' ')"
    return 1
  fi
  return 0
}

role_scope_violation() { # <repo> <pr> <role> <ticket> [base]: print VIOLATION lines, 0 clean / 1 violation
  _rs_repo="$1"; _rs_pr="$2"; _rs_role="$3"; _rs_ticket="$4"; _rs_base="${5:-}"
  _rs_cfg=""; _rs_tmpcfg=""
  if role_scope_test_overrides_ok && [ -n "${ROLE_SCOPE_CONFIG:-}" ]; then
    _rs_cfg="$ROLE_SCOPE_CONFIG"
  else
    # Per-repo BASE-ref config (never platform root, never PR head).
    _rs_tmpcfg="$(mktemp)" || {
      printf 'VIOLATION %s#%s role-scope-unverified: cannot resolve base config\n' "$_rs_repo" "$_rs_pr"; return 1; }
    if [ -n "$_rs_base" ] && role_config_from_api "$GH_AGENT_BIN" "$_rs_repo" "$_rs_base" "$_rs_tmpcfg"; then
      _rs_cfg="$_rs_tmpcfg"
    else
      rm -f "$_rs_tmpcfg"
      printf 'VIOLATION %s#%s role-scope-unverified: cannot fetch base .opencode-scope.json (ref=%s)\n' "$_rs_repo" "$_rs_pr" "$_rs_base"
      return 1
    fi
  fi
  if ! _rs_files="$(pr_files_of "$_rs_repo" "$_rs_pr")"; then
    printf 'VIOLATION %s#%s role-scope-unverified: cannot list changed files\n' "$_rs_repo" "$_rs_pr"
    [ -z "$_rs_tmpcfg" ] || rm -f "$_rs_tmpcfg"; return 1
  fi
  if [ -z "$_rs_files" ]; then
    printf 'VIOLATION %s#%s role-scope-unverified: empty file list (fail closed)\n' "$_rs_repo" "$_rs_pr"
    [ -z "$_rs_tmpcfg" ] || rm -f "$_rs_tmpcfg"; return 1
  fi
  _rs_cr="$(printf '\r')"
  case "$_rs_files" in *"$_rs_cr"*)
    printf 'VIOLATION %s#%s role-scope: CR in path (fail closed)\n' "$_rs_repo" "$_rs_pr"
    [ -z "$_rs_tmpcfg" ] || rm -f "$_rs_tmpcfg"; return 1 ;; esac
  _rs_count="$(printf '%s\n' "$_rs_files" | grep -c . || true)"
  if [ "$_rs_count" -ge 3000 ]; then
    printf 'VIOLATION %s#%s role-scope-unverified: file list may be truncated (%s files, cap 3000, fail closed)\n' "$_rs_repo" "$_rs_pr" "$_rs_count"
    [ -z "$_rs_tmpcfg" ] || rm -f "$_rs_tmpcfg"; return 1
  fi
  _rs_verdicts="$(verdict_file_default "$(role_state_dir "$ROOT_REPO/.opencode-exec")")"
  _rs_off="$(printf '%s\n' "$_rs_files" | role_scope_offenders "$_rs_cfg" "$_rs_role" "$_rs_ticket" "$_rs_verdicts")"
  [ -z "$_rs_tmpcfg" ] || rm -f "$_rs_tmpcfg"
  if [ -n "$_rs_off" ]; then
    printf "VIOLATION %s#%s role-scope: out-of-scope files: %s\n" "$_rs_repo" "$_rs_pr" "$(printf '%s' "$_rs_off" | tr '\n' ' ')"
    return 1
  fi
  # Non-regular modes refused for every role (symlink/gitlink smuggling).
  if ! _rs_sha="$(pr_head_sha_of "$_rs_repo" "$_rs_pr")" || [ -z "$_rs_sha" ]; then
    printf 'VIOLATION %s#%s role-scope-unverified: cannot fetch head SHA\n' "$_rs_repo" "$_rs_pr"
    return 1
  fi
  if ! _rs_trunc="$(pr_tree_truncated "$_rs_repo" "$_rs_sha")"; then
    printf 'VIOLATION %s#%s role-scope-unverified: cannot verify head tree\n' "$_rs_repo" "$_rs_pr"
    return 1
  fi
  case "$_rs_trunc" in true*) printf 'VIOLATION %s#%s role-scope: head tree truncated (fail closed)\n' "$_rs_repo" "$_rs_pr"; return 1;; esac
  if ! _rs_tree="$(pr_tree_of "$_rs_repo" "$_rs_sha")"; then
    printf 'VIOLATION %s#%s role-scope-unverified: cannot list head tree\n' "$_rs_repo" "$_rs_pr"
    return 1
  fi
  _rs_mode_bad="$(printf '%s\n' "$_rs_files" | while IFS= read -r _rs_f || [ -n "${_rs_f:-}" ]; do
    [ -z "${_rs_f:-}" ] && continue
    _rs_hit="$(tree_entry_mode "$_rs_tree" "$_rs_f")"
    [ -z "${_rs_hit:-}" ] && continue
    brain_mode_allowed "$_rs_hit" || printf '%s\n' "$_rs_f"
  done)"
  if [ -n "$_rs_mode_bad" ]; then
    printf "VIOLATION %s#%s role-scope: non-regular file modes: %s\n" "$_rs_repo" "$_rs_pr" "$(printf '%s' "$_rs_mode_bad" | tr '\n' ' ')"
    return 1
  fi
  return 0
}

bootstrap_pr() { # <repo> <pr> <baseoid>: 0 = gate-introducing PR, 2 = infra (non-404 fetch error), 1 = no
  # True only when: base config fetch is an explicit HTTP 404, the diff adds
  # .opencode-scope.json, every other changed file is brain markdown, and no
  # changed file is a symlink/gitlink. Anything else is a normal PR.
  _bp_repo="$1"; _bp_pr="$2"; _bp_base="$3"
  _bp_tmp="$(mktemp)" || return 2
  _bp_status="$(role_config_fetch_status "$GH_AGENT_BIN" "$_bp_repo" "$_bp_base" "$_bp_tmp")"
  rm -f "$_bp_tmp"
  case "$_bp_status" in
    ok) return 1 ;;
    404) ;;
    *) return 2 ;;
  esac
  if ! _bp_files="$(pr_files_of "$_bp_repo" "$_bp_pr")"; then
    return 2
  fi
  _bp_count="$(printf '%s\n' "$_bp_files" | grep -c . || true)"
  [ "$_bp_count" -lt 3000 ] || return 1
  printf '%s\n' "$_bp_files" | grep -Fxq '.opencode-scope.json' || return 1
  _bp_out="$(printf '%s\n' "$_bp_files" | while IFS= read -r _bp_f || [ -n "${_bp_f:-}" ]; do
    [ -z "${_bp_f:-}" ] && continue
    [ "$_bp_f" = ".opencode-scope.json" ] && continue
    brain_path_allowed "$_bp_f" || printf '%s\n' "$_bp_f"
  done)"
  [ -z "$_bp_out" ] || return 1
  if ! _bp_sha="$(pr_head_sha_of "$_bp_repo" "$_bp_pr")" || [ -z "$_bp_sha" ]; then
    return 2
  fi
  if ! _bp_trunc="$(pr_tree_truncated "$_bp_repo" "$_bp_sha")"; then
    return 2
  fi
  case "$_bp_trunc" in true*) return 1;; esac
  if ! _bp_tree="$(pr_tree_of "$_bp_repo" "$_bp_sha")"; then
    return 2
  fi
  _bp_mode_bad="$(printf '%s\n' "$_bp_files" | while IFS= read -r _bp_f || [ -n "${_bp_f:-}" ]; do
    [ -z "${_bp_f:-}" ] && continue
    _bp_hit="$(tree_entry_mode "$_bp_tree" "$_bp_f")"
    [ -z "${_bp_hit:-}" ] && continue
    brain_mode_allowed "$_bp_hit" || printf '%s\n' "$_bp_f"
  done)"
  [ -z "$_bp_mode_bad" ]
}

reviewer_ok() { # <reviewer value>: present and not "none yet"
  lowered="$(printf '%s' "$1" | tr 'A-Z' 'a-z')"
  [ -n "$lowered" ] && case "$lowered" in *"none yet"*) return 1 ;; *) return 0 ;; esac
}

log_has_ticket() { # <ticket>
  LOG="$(log_file)"
  [ -f "$LOG" ] || return 1
  awk -F'\t' -v t="$1" '
    NR==1 && $1=="ts_epoch" { next }
    $7==t { found=1 }
    END { exit !found }
  ' "$LOG"
}

check_one() { # <repo> <pr>: print violations, exit 0 clean / 1 violations / 2 infra
  repo="$1"; pr="$2"
  if ! BODY="$(pr_body_of "$repo" "$pr")"; then
    echo "check-pr-provenance: gh view failed for $repo#$pr" >&2
    printf 'VIOLATION %s#%s gh-view-failed\n' "$repo" "$pr"
    return 2
  fi
  case "$BODY" in
    *"## Agents & models"*) ;;
    *) printf 'VIOLATION %s#%s missing-footer\n' "$repo" "$pr"; return 1 ;;
  esac
  BAD=0
  if printf '%s' "$BODY" | footer_has_duplicates; then
    printf 'VIOLATION %s#%s duplicate-footer-line\n' "$repo" "$pr"
    return 1
  fi
  BUILDER="$(printf '%s' "$BODY" | footer_value_of Builder)"
  if ! builder_ok "$BUILDER"; then
    printf "VIOLATION %s#%s bad-builder: '%s'\n" "$repo" "$pr" "$BUILDER"
    BAD=1
  elif builder_is_dsh "$BUILDER"; then
    # dsh_scope_violation ALWAYS prints its VIOLATION line before returning 1,
    # so the message is never swallowed by set -e (brain_scope_offenders exits 0).
    if ! dsh_scope_violation "$repo" "$pr"; then
      BAD=1
    fi
  fi
  TICKET="$(printf '%s' "$BODY" | footer_value_of Ticket)"
  ROLE="$(printf '%s' "$BODY" | footer_value_of Role)"
  if ! BASE="$(pr_base_of "$repo" "$pr" 2>/dev/null)" || [ -z "$BASE" ]; then
    printf 'VIOLATION %s#%s base-unverified: cannot fetch baseRefOid\n' "$repo" "$pr"
    return 2
  fi
  _bp_rc=0
  if role_name_ok "$ROLE"; then
    bootstrap_pr "$repo" "$pr" "$BASE" || _bp_rc=$?
    if [ "$_bp_rc" = "2" ]; then
      printf 'VIOLATION %s#%s base-unverified: cannot verify bootstrap state\n' "$repo" "$pr"
      return 2
    fi
  fi
  if [ -z "$ROLE" ]; then
    printf "VIOLATION %s#%s bad-role: '(missing)'\n" "$repo" "$pr"
    BAD=1
  elif ! role_name_ok "$ROLE"; then
    printf "VIOLATION %s#%s bad-role: '%s'\n" "$repo" "$pr" "$ROLE"
    BAD=1
  elif [ "$_bp_rc" = "0" ]; then
    : # Gate-introducing PR (ADR-011): narrow bootstrap condition met.
  elif ! role_scope_violation "$repo" "$pr" "$ROLE" "$TICKET" "$BASE"; then
    BAD=1
  fi
  LOG="$(log_file)"
  if [ ! -f "$LOG" ]; then
    echo "check-pr-provenance: no log at $LOG" >&2
    printf 'VIOLATION %s#%s no-log\n' "$repo" "$pr"
    return 2
  fi
  if [ -z "$TICKET" ]; then
    printf 'VIOLATION %s#%s unknown-ticket: (empty)\n' "$repo" "$pr"
    BAD=1
  elif ! log_has_ticket "$TICKET"; then
    printf "VIOLATION %s#%s unknown-ticket: '%s' not in dispatch-log.tsv\n" "$repo" "$pr" "$TICKET"
    BAD=1
  elif { [ "$ROLE" = "designer" ] || [ "$ROLE" = "tester" ]; } && ! log_has_role_lane "$LOG" "$TICKET" "$ROLE"; then
    # Audit is historical: any matching lane dispatch counts (latest-builder
    # strictness applies at merge time, not retroactively here).
    printf "VIOLATION %s#%s role-lane-mismatch: Role '%s' has no %s-lane dispatch for ticket '%s'\n" "$repo" "$pr" "$ROLE" "$ROLE" "$TICKET"
    BAD=1
  fi
  REVIEWER="$(printf '%s' "$BODY" | footer_value_of Reviewer)"
  if ! reviewer_ok "$REVIEWER"; then
    printf "VIOLATION %s#%s reviewer-none: '%s'\n" "$repo" "$pr" "$REVIEWER"
    BAD=1
  fi
  return "$BAD"
}

main_check_provenance() {
  LAST=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --last) [ $# -ge 2 ] || { echo "check-pr-provenance: --last needs a value" >&2; return 2; }; LAST="$2"; shift 2 ;;
      -h|--help) echo "usage: check-pr-provenance.sh [--last N] <owner/repo> [pr-number]"; return 0 ;;
      --*) echo "check-pr-provenance: unknown arg $1" >&2; return 2 ;;
      *) break ;;
    esac
  done
  REPO="${1:-}"; PR="${2:-}"
  if [ -z "$REPO" ]; then
    echo "check-pr-provenance: usage: check-pr-provenance.sh [--last N] <owner/repo> [pr-number]" >&2
    return 2
  fi
  if [ -n "$LAST" ]; then
    case "$LAST" in
      *[!0-9]*|""|"0") echo "check-pr-provenance: --last needs a positive number (got: $LAST)" >&2; return 2 ;;
    esac
    if [ -n "$PR" ]; then
      echo "check-pr-provenance: pr-number not used with --last" >&2
      return 2
    fi
    NUMS="$(list_merged "$REPO" "$LAST")" || return 2
    if [ -z "$NUMS" ]; then
      echo "check-pr-provenance: no merged PRs for $REPO" >&2
      return 0
    fi
    BAD=0; INFRA=0
    for n in $NUMS; do
      set +e
      check_one "$REPO" "$n"
      rc=$?
      set -e
      case "$rc" in
        0) ;;
        2) INFRA=1 ;;
        *) BAD=1 ;;
      esac
    done
    if [ "$INFRA" = "1" ]; then
      return 2
    fi
    return "$BAD"
  fi
  if [ -z "$PR" ]; then
    echo "check-pr-provenance: usage: check-pr-provenance.sh [--last N] <owner/repo> [pr-number]" >&2
    return 2
  fi
  case "$PR" in
    *[!0-9]*|"") echo "check-pr-provenance: pr-number must be numeric (got: $PR)" >&2; return 2 ;;
  esac
  check_one "$REPO" "$PR"
}

# Skip main when sourced (tests source this file for its functions).
if [ "${BASH_SOURCE-$0}" = "$0" ]; then
  main_check_provenance "$@"
fi
