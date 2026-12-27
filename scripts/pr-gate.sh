#!/usr/bin/env bash
# shellcheck shell=bash
# pr-gate.sh - shared merge-gate library sourced by pr-merge.sh and
# auto-merge-deps.sh (audit-p0 G1, P0-1). Sourced only: function definitions,
# no exec side effects. One PR-detail definition and one CI-rollup definition
# for both merge paths, so they cannot diverge.
#
# prgate_fetch_detail <repo> <pr> <outfile-json> [extra-fields-csv]
#   ONE gh call fetching number,title,body,headRefName,headRefOid,
#   baseRefName,baseRefOid,statusCheckRollup (plus caller-requested extra fields,
#   comma-separated, e.g. auto-merge-deps.sh additions/deletions/
#   reviewDecision/files/url). Empty <repo> omits --repo. Binary resolution:
#   $GH_AGENT_BIN, else $GH_BIN, else $GH_AGENT, else gh-agent.sh beside
#   this file (the pr-merge.sh/auto-merge-deps.sh pattern).
#
# prgate_ci_green <detail-json>
#   Exit 0 iff statusCheckRollup is present, non-empty, and every entry is
#   completed-success:
#     CheckRun (or bare conclusion entry): conclusion in
#       {SUCCESS, NEUTRAL, SKIPPED} — SKIPPED counts green (a skipped check
#       ran no code that could fail; required checks skipped by a workflow
#       are a branch-protection concern, not a red rollup).
#     StatusContext: state == SUCCESS.
#   Any FAILURE/TIMED_OUT/CANCELLED/ACTION_REQUIRED/other conclusion,
#   non-SUCCESS state, pending entry, or null/missing conclusion/state is
#   NOT green. Empty or missing rollup is NOT green (missing CI, never green).
#
# prgate_review_outcome <state-dir> <ticket> <head-sha>
#   Exit 0 and print the model iff <state-dir>/review-outcomes.tsv has an
#   "ok" row for ticket + head_sha (columns: ts_epoch ts_iso ticket
#   head_sha outcome model lane). Prints nothing and exits 1 otherwise.

_PRGATE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

prgate_fetch_detail() { # <repo> <pr> <outfile-json> [extra-fields-csv]
  local _repo="${1:-}" _pr="${2:-}" _out="${3:-}" _extra="${4:-}"
  local _bin="${GH_AGENT_BIN:-${GH_BIN:-${GH_AGENT:-$_PRGATE_DIR/gh-agent.sh}}}"
  local _fields="number,title,body,headRefName,headRefOid,baseRefName,baseRefOid,statusCheckRollup"
  [ -n "$_pr" ] && [ -n "$_out" ] || return 1
  [ -z "$_extra" ] || _fields="$_fields,$_extra"
  if [ -n "$_repo" ]; then
    "$_bin" pr view "$_pr" --repo "$_repo" --json "$_fields" >"$_out"
  else
    "$_bin" pr view "$_pr" --json "$_fields" >"$_out"
  fi
}

prgate_ci_green() { # <detail-json>: 0 iff rollup present and every entry green
  local _f="${1:-}"
  [ -n "$_f" ] && [ -f "$_f" ] || return 1
  command -v python3 >/dev/null 2>&1 || return 1
  python3 - "$_f" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        d = json.load(fh)
except Exception:
    raise SystemExit(1)
roll = d.get("statusCheckRollup") if isinstance(d, dict) else None
if not isinstance(roll, list) or len(roll) == 0:
    raise SystemExit(1)
GREEN = ("SUCCESS", "NEUTRAL", "SKIPPED")
for c in roll:
    if not isinstance(c, dict):
        raise SystemExit(1)
    typ = str(c.get("__typename", "") or "")
    if typ == "StatusContext":
        if str(c.get("state") or "").upper() != "SUCCESS":
            raise SystemExit(1)
        continue
    if typ == "CheckRun":
        concl = c.get("conclusion")
        if concl is None or str(concl).upper() not in GREEN:
            raise SystemExit(1)
        status = str(c.get("status") or "").upper()
        if status and status != "COMPLETED":
            raise SystemExit(1)
        continue
    # No __typename (fixtures / partial payloads): conclusion wins when the
    # key is present (null is NOT green), else a StatusContext-like state.
    if "conclusion" in c:
        concl = c.get("conclusion")
        if concl is None or str(concl).upper() not in GREEN:
            raise SystemExit(1)
    elif "state" in c:
        if str(c.get("state") or "").upper() != "SUCCESS":
            raise SystemExit(1)
    else:
        raise SystemExit(1)
raise SystemExit(0)
PY
}

prgate_review_outcome() { # <state-dir> <ticket> <head-sha>: print model on ok row
  local _dir="${1:-}" _ticket="${2:-}" _sha="${3:-}" _f _m
  _f="$_dir/review-outcomes.tsv"
  [ -n "$_dir" ] && [ -n "$_ticket" ] && [ -n "$_sha" ] && [ -f "$_f" ] || return 1
  _m="$(awk -F'\t' -v t="$_ticket" -v s="$_sha" '
    NR==1 && $1=="ts_epoch" { next }
    $3==t && $4==s && $5=="ok" { m=$6 }
    END { print m }
  ' "$_f")"
  [ -n "$_m" ] || return 1
  printf '%s\n' "$_m"
}
