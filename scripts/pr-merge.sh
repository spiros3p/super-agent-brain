#!/usr/bin/env bash
# Merge a PR via the agent token after stamping the reviewer into the footer.
# Usage: pr-merge.sh <owner/repo> <pr-number> [--reviewer-agent <a> --reviewer-model <m>] [--expect-head <sha>]
# Fail closed: refuses when the body lacks "## Agents & models", the Builder
# line is empty/unknown, a dsh/orchestrator Builder PR touches files outside
# the brain-markdown allowlist (or its file list cannot be fetched), the
# Role line is unknown or the PR touches files outside the role scope
# (.opencode-scope.json; designer/tester fail closed without it; build needs
# an audit-confirmed test-bug verdict to touch build_forbidden paths), or the
# base is production or not in PR_MERGE_ALLOWED_BASES (default dev), CI is not
# green (statusCheckRollup), or no ok review-outcome row binds ticket+head SHA
# in review-outcomes.tsv. Records the reviewer (model stamped from that
# outcome row) via gh pr edit, then merges with
# gh-agent pr merge --merge and prints the merge commit. Never tags.
set -Eeuo pipefail
trap 'echo "[ERR] line $LINENO: $BASH_COMMAND" >&2' ERR

# shellcheck disable=SC3028
_SCRIPT="${BASH_SOURCE:-$0}"
ROOT="$(cd "$(dirname "$_SCRIPT")" && pwd)"
# shellcheck disable=SC1091
. "$ROOT/brain-builder-scope.sh"
# shellcheck disable=SC1091
. "$ROOT/role-scope.sh"
# shellcheck disable=SC1091
. "$ROOT/dispatch-rules.sh"
# shellcheck disable=SC1091
. "$ROOT/pr-gate.sh"
# shellcheck disable=SC1091
. "$ROOT/ledger-lib.sh"
ROOT_REPO="$(cd "$ROOT/.." && pwd -P)"
# Gated env hook (P2-1): GH_AGENT honored only under
# ROLE_SCOPE_ALLOW_TESTS=1 (conf-lib test_hook_allowed, pulled in via
# the pr-gate.sh source above); production uses the sibling default.
GH_AGENT_BIN="$ROOT/gh-agent.sh"
if declare -F test_hook_allowed >/dev/null 2>&1 && test_hook_allowed; then
  GH_AGENT_BIN="${GH_AGENT:-$GH_AGENT_BIN}"
fi
REVIEW_JSON="${REVIEW_JSON_FILE:-$ROOT/../opencode/models/review.json}"

review_field() { # <field>: read one string field from the review lane file
  sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$REVIEW_JSON" | head -n 1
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

replace_reviewer() { # <new-reviewer>: swap the "- Reviewer:" line inside the
  # "## Agents & models" footer only (stdin -> stdout); exit 1 when the
  # footer has no Reviewer line (caller refuses the merge).
  awk -v r="$1" '
    /^## Agents & models/ { infooter=1; print; next }
    infooter && /^## / { infooter=0 }
    infooter && !done && $0 ~ /^- Reviewer:/ { print "- Reviewer: " r; done=1; next }
    { print }
    END { if (!done) exit 1 }
  '
}

merge_log_file() {
  printf '%s/dispatch-log.tsv' "$(role_state_dir "$ROOT_REPO/.opencode-exec")"
}

merge_outcomes_state_dir() {
  # Outcomes/log state-env gating (sonnet-phase1 S3): OPENCODE_EXEC_STATE
  # is honored ONLY under ROLE_SCOPE_ALLOW_TESTS=1 (role_state_dir, the
  # same rule the governor mirrors); in production both outcomes and log
  # resolve to the default <root>/.opencode-exec dir, so an alt-state
  # env can never inject evidence into a production merge.
  role_state_dir "$ROOT_REPO/.opencode-exec"
}

log_has_review_ticket() { # <ticket>: true when dispatch-log has a review-lane row
  # for the ticket (lane "review" or its "review-fallback" chain rung).
  # Index-first with ledger_rows scan fallback (ledger-lib.sh, B8).
  LOG="$(merge_log_file)"
  [ -n "${1:-}" ] || return 1
  ledger_has_review "$LOG" "$1"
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

  # One detail fetch via the shared lib (scripts/pr-gate.sh): BODY, BASE,
  # BASEOID, head SHA and statusCheckRollup ALL come from this single call
  # (the only pre-merge `pr view`). Post-merge mergeCommit fetch stays.
  DETAIL_FILE="$(mktemp)" || return $?
  if ! prgate_fetch_detail "$REPO" "$PR" "$DETAIL_FILE"; then
    echo "pr-merge: $REPO#$PR cannot fetch PR detail, refusing (fail closed)" >&2
    rm -f "$DETAIL_FILE"
    return 1
  fi
  BODY="$(python3 - "$DETAIL_FILE" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        print(json.load(fh).get("body") or "")
except Exception:
    print("")
PY
)" || BODY=""
  BASE="$(python3 - "$DETAIL_FILE" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        print(json.load(fh).get("baseRefName") or "")
except Exception:
    print("")
PY
)" || BASE=""
  BASEOID="$(python3 - "$DETAIL_FILE" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        print(json.load(fh).get("baseRefOid") or "")
except Exception:
    print("")
PY
)" || BASEOID=""
  if [ -z "$BASEOID" ]; then
    echo "pr-merge: $REPO#$PR cannot resolve baseRefOid, refusing (fail closed)" >&2
    rm -f "$DETAIL_FILE"
    return 1
  fi
  HEAD_SHA="$(python3 - "$DETAIL_FILE" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        print(json.load(fh).get("headRefOid") or "")
except Exception:
    print("")
PY
)" || HEAD_SHA=""
  CI_GREEN=0
  if prgate_ci_green "$DETAIL_FILE"; then CI_GREEN=1; fi
  CI_SUMMARY="$(python3 - "$DETAIL_FILE" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        roll = json.load(fh).get("statusCheckRollup")
except Exception:
    print("unreadable")
    raise SystemExit(0)
if not isinstance(roll, list) or len(roll) == 0:
    print("empty/missing")
else:
    parts = []
    for c in roll:
        if not isinstance(c, dict):
            parts.append("malformed")
        else:
            parts.append(str(c.get("conclusion") or c.get("state") or c.get("status") or "null"))
    print(",".join(parts))
PY
)" || CI_SUMMARY="unreadable"
  rm -f "$DETAIL_FILE"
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
  # Default-branch ruleset gate (sonnet-audit S6): merges to the
  # detected default branch require a verified active covering GitHub
  # ruleset, regardless of PR_MERGE_ALLOWED_BASES (the allowlist can
  # never open a default branch). Detection failure refuses only for
  # candidate-default bases (main/master); other bases proceed to the
  # allowlist below.
  _default_branch=""; _ruleset_ok=0
  _default_branch="$(prgate_default_branch "$REPO" 2>/dev/null || true)"
  if [ -n "$_default_branch" ] && [ "$BASE" = "$_default_branch" ]; then
    if ! prgate_ruleset_covers "$REPO" "$BASE" "$_default_branch"; then
      echo "pr-merge: refusing to merge default-branch PR $REPO#$PR: no active GitHub ruleset covers '$BASE' (see scripts/init.sh ruleset offer; run once as owner); PR_MERGE_ALLOWED_BASES cannot open a default branch" >&2
      return 64
    fi
    _ruleset_ok=1
  elif [ -z "$_default_branch" ]; then
    case "$BASE" in
      main|master)
        echo "pr-merge: refusing to merge candidate-default-branch PR $REPO#$PR: cannot detect the repository default branch (gh api + origin/HEAD both unavailable); fail closed" >&2
        return 64 ;;
    esac
  fi
  ALLOWED_BASES="${PR_MERGE_ALLOWED_BASES:-dev}"
  if [ "$_ruleset_ok" != "1" ]; then
    case ",${ALLOWED_BASES}," in
      *",${BASE},"*) ;;
      *) echo "pr-merge: refusing to merge base '$BASE' (allowed: $ALLOWED_BASES; set PR_MERGE_ALLOWED_BASES to override)" >&2; return 64 ;;
    esac
  fi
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
  if builder_is_dsh "$BUILDER"; then
    # dsh/orchestrator brain PR: provenance is the path-scope check above
    # plus ticket-in-log; no executor lane ran, so no lane row can exist.
    :
  elif [ "$ROLE" = "build" ]; then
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

  # Green CI required (P0-1): rollup verified from the detail fetch above.
  if [ "$CI_GREEN" != "1" ]; then
    echo "pr-merge: $REPO#$PR refusing: CI not green (statusCheckRollup: $CI_SUMMARY)" >&2
    return 1
  fi
  EXPLICIT_MODEL="$R_MODEL"
  if [ -z "$R_AGENT" ]; then
    [ -f "$REVIEW_JSON" ] || { echo "pr-merge: missing $REVIEW_JSON" >&2; return 1; }
    R_AGENT="$(review_field agent)"
  fi
  if [ -z "$R_AGENT" ]; then
    echo "pr-merge: reviewer agent unresolved" >&2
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
    echo "pr-merge: refusing to stamp reviewer without review evidence for ticket '$TICKET' in dispatch-log.tsv (lane review|review-fallback)" >&2
    return 1
  fi
  # Outcome-bound review (P0-1/P0-6): the stamped reviewer model comes from
  # the ok review-outcomes.tsv row for ticket + head SHA (written by
  # opencode-exec.sh after a successful review-lane run), never from a flag
  # or the default lane file. Legacy reviews without an outcome row refuse.
  MERGE_STATE_DIR="$(merge_outcomes_state_dir)"
  if ! R_MODEL="$(prgate_review_outcome "$MERGE_STATE_DIR" "$TICKET" "$HEAD_SHA")"; then
    echo "pr-merge: $REPO#$PR refusing to stamp reviewer without review evidence: no ok review outcome for ticket '$TICKET' at head $HEAD_SHA in review-outcomes.tsv (legacy pre-G1 reviews without an outcome row are refused)" >&2
    return 1
  fi
  # As-run reviewer model (deerflow-port S3): latest sidecar row for
  # ticket+head in review-model-checks.tsv. mismatch (served model !=
  # configured) refuses the merge; ok stamps the as-run model; unknown
  # (no usable session-DB evidence) stamps '<model> (unverified)'.
  _asrun_out="$(prgate_review_model "$MERGE_STATE_DIR" "$TICKET" "$HEAD_SHA")"
  _asrun_verdict="${_asrun_out%% *}"
  _asrun_model="${_asrun_out#* }"
  [ "$_asrun_model" != "$_asrun_out" ] || _asrun_model=""
  case "$_asrun_verdict" in
    ok)
      [ -n "$_asrun_model" ] && R_MODEL="$_asrun_model"
      ;;
    mismatch)
      echo "pr-merge: $REPO#$PR refusing to stamp reviewer: as-run reviewer model '$_asrun_model' mismatches configured review model '$R_MODEL' for ticket '$TICKET' at head $HEAD_SHA (review-model-checks.tsv verdict mismatch)" >&2
      return 1
      ;;
    *)
      R_MODEL="$R_MODEL (unverified)"
      ;;
  esac
  # Explicit --reviewer-model check (S3 fix): against the FINAL stamped
  # base model after as-run resolution (suffix stripped), so an explicit
  # model naming the as-run (not merely the outcome-row) model passes,
  # and one naming only the superseded outcome model refuses. With no
  # as-run override the stamped base is the outcome-row model, keeping
  # the original outcome-row explicit check's semantics.
  if [ -n "$EXPLICIT_MODEL" ] && [ "$EXPLICIT_MODEL" != "${R_MODEL% (unverified)}" ]; then
    echo "pr-merge: $REPO#$PR refusing: --reviewer-model '$EXPLICIT_MODEL' disagrees with stamped reviewer model '${R_MODEL% (unverified)}' for ticket '$TICKET' at head $HEAD_SHA (outcome row + as-run resolution)" >&2
    return 1
  fi
  BUILDER_MODEL="${BUILDER##* / }"
  if ! builder_is_dsh "$BUILDER"; then
    # Opencode builders (C4 interim trust, sonnet-audit-2 P2-4): the
    # builder model comes from the dispatch-log run record joined to
    # dispatch-outcomes by PR head (prgate_builder_model) -- the footer
    # is agent-writable text, so there is NO footer fallback here; a
    # footer/log disagreement also refuses. dsh builders above stay
    # footer-keyed (documented exception: no executor dispatch exists).
    _log_model=""
    if ! _log_model="$(prgate_builder_model "$(merge_outcomes_state_dir)" "$TICKET" "$REPO" "$ROLE" "$HEAD_SHA")"; then
      echo "pr-merge: $REPO#$PR refusing: no dispatch-log builder evidence for ticket '$TICKET' role '$ROLE' at head $HEAD_SHA in $(merge_outcomes_state_dir) (dispatch-log + dispatch-outcomes head join; footer model is not trusted evidence, C4)" >&2
      return 1
    fi
    if [ -n "$BUILDER_MODEL" ] && [ "$BUILDER_MODEL" != "$_log_model" ]; then
      echo "pr-merge: $REPO#$PR refusing: footer Builder model '$BUILDER_MODEL' disagrees with dispatch-log builder model '$_log_model' for ticket '$TICKET' role '$ROLE' (C4)" >&2
      return 1
    fi
    BUILDER_MODEL="$_log_model"
  fi
  BF="$(dr_model_family "$BUILDER_MODEL")"
  RF="$(dr_model_family "${R_MODEL% (unverified)}")"
  if [ -n "$BF" ] && [ "$BF" = "$RF" ]; then
    echo "pr-merge: reviewer model family '$RF' must differ from builder family '$BF' (ADR-005)" >&2
    return 1
  fi
  REVIEWER="opencode / $R_AGENT / $R_MODEL"

  CURRENT="$(printf '%s' "$BODY" | footer_value_of Reviewer)"
  if [ "$CURRENT" != "$REVIEWER" ]; then
    if ! NEWBODY="$(printf '%s\n' "$BODY" | replace_reviewer "$REVIEWER")"; then
      echo "pr-merge: $REPO#$PR footer '## Agents & models' has no Reviewer line, refusing (fail closed)" >&2
      return 1
    fi
    "$GH_AGENT_BIN" pr edit "$PR" --repo "$REPO" --body "$NEWBODY" || return $?
  fi
  # Race guard: only merge the reviewed head SHA.
  "$GH_AGENT_BIN" pr merge "$PR" --repo "$REPO" --merge --match-head-commit "$HEAD_SHA" || return $?
  "$GH_AGENT_BIN" pr view "$PR" --repo "$REPO" --json mergeCommit --jq .mergeCommit.oid || return $?
}

# Skip main when sourced (tests source this file for its functions).
# shellcheck disable=SC3028
if [ "${BASH_SOURCE-$0}" = "$0" ]; then
  main_pr_merge "$@"
fi
