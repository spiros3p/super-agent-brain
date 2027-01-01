#!/usr/bin/env bash
# shellcheck shell=bash
# pr-gate.sh - shared merge-gate library sourced by pr-merge.sh. Sourced
# only: function definitions, no exec side effects. One PR-detail
# definition for the merge path (step 8a: CI rollup is informational only;
# merge evidence is wrapper-bound review + local verify at head, E7).
#
# prgate_fetch_detail <repo> <pr> <outfile-json> [extra-fields-csv]
#   ONE gh call fetching number,title,body,headRefName,headRefOid,
#   baseRefName,baseRefOid,statusCheckRollup (plus caller-requested extra fields,
#   comma-separated, e.g. additions/deletions/
#   reviewDecision/files/url). Empty <repo> omits --repo. Binary resolution:
#   $GH_AGENT_BIN, else $GH_BIN, else $GH_AGENT, else gh-agent.sh beside
#   this file (the pr-merge.sh pattern). Env seams
#   honored ONLY under ROLE_SCOPE_ALLOW_TESTS=1 (conf-lib
#   test_hook_allowed, sonnet-audit-2 P2-1); production falls straight
#   to the sibling gh-agent.sh.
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
#   Named required checks (S2): when PR_MERGE_REQUIRED_CHECKS is non-empty
#   (non-whitespace env wins; set-but-empty/whitespace env falls back to
#   the commented-form workspace.conf key
#   `# PR_MERGE_REQUIRED_CHECKS=a,b` via conf-lib conf_value), every listed
#   context (CheckRun name / StatusContext context) must additionally be
#   present with conclusion/state SUCCESS — SKIPPED/NEUTRAL/absent refuse.
#   Entries are whitespace-trimmed, empty entries ignored. Unset/empty
#   keeps the legacy predicate above unchanged.
#
# prgate_review_outcome <state-dir> <ticket> <head-sha>
#   Exit 0 and print the model iff the LATEST row (file order) for
#   ticket + head_sha in <state-dir>/review-outcomes.tsv is "ok"
#   (columns: ts_epoch ts_iso ticket head_sha outcome model lane
#   [evidence_class] — the optional 8th column (ADR-016) is ignored
#   here; 7-column legacy rows read identically).
#   A later rejected/unverified/other row supersedes an earlier ok
#   (latest-wins revocation, ADR-016) and a later ok re-review
#   supersedes an earlier rejected/unverified. Prints nothing and
#   exits 1 otherwise.

_PRGATE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# conf-lib (conf_value) for the named-checks config below. pr-merge.sh /
# pr-merge.sh does not source it itself, and it is side-effect
# free (function definitions only), so sourcing here is safe; the guard
# avoids re-sourcing when a caller already loaded it.
if ! declare -F conf_value >/dev/null 2>&1; then
  # shellcheck source=conf-lib.sh
  . "$_PRGATE_DIR/conf-lib.sh" 2>/dev/null || true
fi

prgate_required_checks() { # print raw PR_MERGE_REQUIRED_CHECKS (non-empty env wins, else workspace.conf)
  # Set-but-empty/whitespace env is treated as unset (falls back to conf);
  # explicit disable is only unset env + empty/absent conf value.
  if [ -n "${PR_MERGE_REQUIRED_CHECKS+x}" ] && [ -n "${PR_MERGE_REQUIRED_CHECKS//[[:space:]]/}" ]; then
    printf '%s' "$PR_MERGE_REQUIRED_CHECKS"
    return 0
  fi
  if declare -F conf_value >/dev/null 2>&1; then
    conf_value "${PR_GATE_WORKSPACE_CONF:-$_PRGATE_DIR/workspace.conf}" PR_MERGE_REQUIRED_CHECKS
  fi
}

prgate_fetch_detail() { # <repo> <pr> <outfile-json> [extra-fields-csv]
  local _repo="${1:-}" _pr="${2:-}" _out="${3:-}" _extra="${4:-}"
  local _bin=""
  _bin="$(_prgate_resolve_gh_bin)"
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
  local _f="${1:-}" _required=""
  [ -n "$_f" ] && [ -f "$_f" ] || return 1
  command -v python3 >/dev/null 2>&1 || return 1
  _required="$(prgate_required_checks)"
  python3 - "$_f" "$_required" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        d = json.load(fh)
except Exception:
    raise SystemExit(1)
roll = d.get("statusCheckRollup") if isinstance(d, dict) else None
if not isinstance(roll, list) or len(roll) == 0:
    raise SystemExit(1)
required = []
if len(sys.argv) > 2:
    required = [p.strip() for p in sys.argv[2].split(",")]
    required = [p for p in required if p]
GREEN = ("SUCCESS", "NEUTRAL", "SKIPPED")
named = {}  # context name -> list of strict-SUCCESS booleans (one per entry)
for c in roll:
    if not isinstance(c, dict):
        raise SystemExit(1)
    typ = str(c.get("__typename", "") or "")
    cname = str(c.get("name") or c.get("context") or "")
    strict_ok = False
    if typ == "StatusContext":
        if str(c.get("state") or "").upper() != "SUCCESS":
            raise SystemExit(1)
        strict_ok = True
    elif typ == "CheckRun":
        concl = c.get("conclusion")
        if concl is None or str(concl).upper() not in GREEN:
            raise SystemExit(1)
        status = str(c.get("status") or "").upper()
        if status and status != "COMPLETED":
            raise SystemExit(1)
        strict_ok = str(concl).upper() == "SUCCESS"
    elif "conclusion" in c:
        # No __typename (fixtures / partial payloads): conclusion wins when
        # the key is present (null is NOT green).
        concl = c.get("conclusion")
        if concl is None or str(concl).upper() not in GREEN:
            raise SystemExit(1)
        strict_ok = str(concl).upper() == "SUCCESS"
    elif "state" in c:
        if str(c.get("state") or "").upper() != "SUCCESS":
            raise SystemExit(1)
        strict_ok = True
    else:
        raise SystemExit(1)
    if cname:
        named.setdefault(cname, []).append(strict_ok)
for req in required:
    vals = named.get(req)
    if not vals or not all(vals):
        raise SystemExit(1)
raise SystemExit(0)
PY
}

prgate_normalize_remote() { # <remote-url>: print owner/repo normalized (strip scheme/host/.git/trailing /)
  local _r="${1:-}"
  _r="$(printf '%s' "$_r" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  _r="${_r%/}"
  _r="${_r%.git}"
  case "$_r" in
    *://*) _r="${_r#*://*/}" ;;
    *@*:*) _r="${_r##*:}" ;;
  esac
  case "$_r" in
    github.com/*) _r="${_r#github.com/}" ;;
  esac
  printf '%s' "$_r"
}

prgate_builder_repo_keys() { # <owner/repo>: print candidate dispatch-log repo keys, one per line as "col10<TAB>col11abs"; rc1 when none derivable
  # Candidates (C4): the 'platform' special case (this repo root's own
  # origin remote normalizes to <owner/repo>) plus every workspace.conf
  # service row '<dir>|<remote>' whose normalized remote matches
  # (col10 = dir as written, col11 = $ROOT/<dir>). Conf path honors the
  # PR_GATE_WORKSPACE_CONF override (same seam prgate_required_checks uses).
  local _want="${1:-}" _conf="" _root="" _line="" _dir="" _remote="" _norm="" _origin="" _hit=0
  [ -n "$_want" ] || return 1
  _conf="${PR_GATE_WORKSPACE_CONF:-$_PRGATE_DIR/workspace.conf}"
  _root="$(cd "$_PRGATE_DIR/.." && pwd -P)"
  _origin="$(git -C "$_root" remote get-url origin 2>/dev/null || true)"
  if [ -n "$_origin" ] && [ "$(prgate_normalize_remote "$_origin")" = "$_want" ]; then
    printf 'platform\t%s\n' "$_root"
    _hit=1
  fi
  if [ -r "$_conf" ]; then
    while IFS= read -r _line || [ -n "$_line" ]; do
      case "$_line" in ''|'#'*) continue ;; esac
      case "$_line" in *'|'*) ;; *) continue ;; esac
      _dir="$(printf '%s' "${_line%%|*}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
      _remote="$(printf '%s' "${_line#*|}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
      [ -n "$_dir" ] && [ -n "$_remote" ] || continue
      _norm="$(prgate_normalize_remote "$_remote")"
      if [ -n "$_norm" ] && [ "$_norm" = "$_want" ]; then
        printf '%s\t%s/%s\n' "$_dir" "$_root" "$_dir"
        _hit=1
      fi
    done < "$_conf"
  fi
  [ "$_hit" -eq 1 ]
}

prgate_builder_model() { # <state-dir> <ticket> <owner/repo> <role> <pr-head-sha>: print dispatch-log builder model, rc1 unproven
  # C4 interim trust (sonnet-audit-2 P2-4): the builder model is read
  # from the wrapper's own dispatch-log run record (latest row for
  # ticket + resolved repo key + role lane incl. -fallback), joined to
  # dispatch-outcomes.tsv by ticket + repo key + lane + rc=0 + head ==
  # PR head + outcome ts >= log row ts. Any gap -> rc1 (caller refuses;
  # no footer fallback at merge time). Ledger rows stream across
  # rotations via ledger_rows when available (guarded pull-in beside
  # this file, conf-lib pattern), else plain cat of the current file.
  local _state="${1:-}" _ticket="${2:-}" _repo="${3:-}" _role="${4:-}" _head="${5:-}"
  local _keys="" _log="" _outcomes="" _k10="" _k11="" _sel="" _sel_ts="" _sel_model=""
  [ -n "$_state" ] && [ -n "$_ticket" ] && [ -n "$_repo" ] && [ -n "$_role" ] && [ -n "$_head" ] || return 1
  _keys="$(prgate_builder_repo_keys "$_repo")" || return 1
  _k10="$(printf '%s\n' "$_keys" | cut -f1 | paste -sd "$(printf '\037')" -)"
  _k11="$(printf '%s\n' "$_keys" | cut -f2 | paste -sd "$(printf '\037')" -)"
  _log="$_state/dispatch-log.tsv"
  _outcomes="$_state/dispatch-outcomes.tsv"
  [ -r "$_log" ] || return 1
  if ! declare -F ledger_rows >/dev/null 2>&1 && [ -f "$_PRGATE_DIR/ledger-lib.sh" ]; then
    # shellcheck disable=SC1091
    . "$_PRGATE_DIR/ledger-lib.sh" 2>/dev/null || true
  fi
  _sel=""
  if declare -F ledger_rows >/dev/null 2>&1; then
    _sel="$(ledger_rows "$_log" 2>/dev/null | awk -F'\t' -v t="$_ticket" -v r="$_role" -v keys="$_k10" -v abss="$_k11" '
      BEGIN { n = split(keys, K, "\037"); m = split(abss, A, "\037") }
      $7 == t && ($3 == r || $3 == r "-fallback") && $5 != "" {
        ok = 0
        for (i = 1; i <= n; i++) if (K[i] != "" && $10 == K[i]) ok = 1
        for (i = 1; i <= m; i++) if (A[i] != "" && $11 == A[i]) ok = 1
        if (ok) { ts = $1; model = $5 }
      }
      END { if (model != "") { print ts; print model } }')" || _sel=""
  fi
  if [ -z "$_sel" ]; then
    _sel="$(cat "$_log" 2>/dev/null | awk -F'\t' -v t="$_ticket" -v r="$_role" -v keys="$_k10" -v abss="$_k11" '
      BEGIN { n = split(keys, K, "\037"); m = split(abss, A, "\037") }
      $7 == t && ($3 == r || $3 == r "-fallback") && $5 != "" {
        ok = 0
        for (i = 1; i <= n; i++) if (K[i] != "" && $10 == K[i]) ok = 1
        for (i = 1; i <= m; i++) if (A[i] != "" && $11 == A[i]) ok = 1
        if (ok) { ts = $1; model = $5 }
      }
      END { if (model != "") { print ts; print model } }')" || return 1
  fi
  [ -n "$_sel" ] || return 1
  _sel_ts="$(printf '%s\n' "$_sel" | head -n 1)"
  _sel_model="$(printf '%s\n' "$_sel" | tail -n 1)"
  [ -n "$_sel_ts" ] && [ -n "$_sel_model" ] || return 1
  [ -r "$_outcomes" ] || return 1
  awk -F'\t' -v t="$_ticket" -v r="$_role" -v keys="$_k10" -v ts0="$_sel_ts" -v head="$_head" '
    BEGIN { n = split(keys, K, "\037") }
    $3 == t && ($4 == r || $4 == r "-fallback") && $6 == 0 && $1 >= ts0 && $7 == head {
      ok = 0
      for (i = 1; i <= n; i++) if (K[i] != "" && $5 == K[i]) ok = 1
      if (ok) found = 1
    }
    END { exit(found ? 0 : 1) }' "$_outcomes" || return 1
  printf '%s\n' "$_sel_model"
}

prgate_review_model() { # <state-dir> <ticket> <head-sha>: print "<verdict> <as_run>" of latest matching sidecar row
  # Legacy as-run evidence (writer deleted step 8a): reads <state-dir>/review-model-checks.tsv
  # (ts_epoch ticket repo head_sha configured as_run verdict) with the
  # same latest-row-wins awk pattern as prgate_review_outcome below;
  # the legacy writer read the same file the same way.
  # Missing sidecar/row prints "unknown" and returns 0 so the stamp
  # path in pr-merge.sh is uniform (unknown stamps '(unverified)').
  local _dir="${1:-}" _ticket="${2:-}" _sha="${3:-}" _f _m
  _f="$_dir/review-model-checks.tsv"
  _m=""
  if [ -n "$_dir" ] && [ -n "$_ticket" ] && [ -n "$_sha" ] && [ -f "$_f" ]; then
    _m="$(awk -F'\t' -v t="$_ticket" -v s="$_sha" '
      NR==1 && $1=="ts_epoch" { next }
      $2==t && $4==s { verdict=$7; asrun=$6 }
      END { if (verdict != "") printf "%s %s", verdict, asrun }
    ' "$_f")"
  fi
  [ -n "$_m" ] || _m="unknown"
  printf '%s\n' "$_m"
}

prgate_review_outcome() { # <state-dir> <ticket> <head-sha>: print model iff latest matching row is ok
  local _dir="${1:-}" _ticket="${2:-}" _sha="${3:-}" _f _m
  _f="$_dir/review-outcomes.tsv"
  [ -n "$_dir" ] && [ -n "$_ticket" ] && [ -n "$_sha" ] && [ -f "$_f" ] || return 1
  _m="$(awk -F'\t' -v t="$_ticket" -v s="$_sha" '
    NR==1 && $1=="ts_epoch" { next }
    $3==t && $4==s { outcome=$5; m=$6 }
    END { if (outcome=="ok") print m }
  ' "$_f")"
  [ -n "$_m" ] || return 1
  printf '%s\n' "$_m"
}

prgate_verify_evidence() { # <state-dir> <ticket> <head-sha> [owner/repo]: E7 local-verify-at-exact-head (step 8a)
  # rc0 iff a dispatch-outcomes row binds ticket+head with rc=0 AND the
  # step-3 verify gate passed for that head. Primary source:
  # verify-outcomes.tsv (ticket repo lane head verify), written by the
  # wrapper at dispatch finalize from its per-run verify= line and bound
  # to the dispatch's final head. Legacy fallback (pre-8a dispatches):
  # rc=0 dispatch row at head + verify=pass in the per-run last-run.txt
  # for that repo+ticket. Repo-key filtering (dispatch-log col10/col11
  # candidates) applies only when derivable from <owner/repo>; stale-head
  # or missing evidence never passes; latest verify row at the head wins
  # (a later fail/blocked revokes an earlier pass), legacy fallback only
  # when no verify-outcomes row matches.
  local _dir="${1:-}" _ticket="${2:-}" _head="${3:-}" _repo="${4:-}" _keys="" _k10="" _vf="" _df="" _out=""
  [ -n "$_dir" ] && [ -n "$_ticket" ] && [ -n "$_head" ] || return 1
  _df="$_dir/dispatch-outcomes.tsv"; [ -r "$_df" ] || return 1
  if [ -n "$_repo" ]; then _keys="$(prgate_builder_repo_keys "$_repo" 2>/dev/null || true)"; fi
  _k10="$(printf '%s\n' "$_keys" | cut -f1 | paste -sd "$(printf '\037')" -)"
  _out="$(awk -F'\t' -v t="$_ticket" -v h="$_head" -v keys="$_k10" '
    BEGIN { n = split(keys, K, "\037") }
    $3==t && $7==h && $6==0 { ok=0; if (n==0 || keys=="") ok=1; else for (i=1;i<=n;i++) if (K[i]!="" && $5==K[i]) ok=1; if (ok) found=1 }
    END { exit(found ? 0 : 1) }' "$_df")" || return 1
  _vf="$_dir/verify-outcomes.tsv"
  if [ -r "$_vf" ]; then
    # Latest matching row wins (E7 fix): a fail/blocked row at this head
    # revokes an earlier pass, and the headless legacy fallback below
    # applies ONLY when no verify-outcomes row matches ticket+head.
    _vlatest="$(awk -F'\t' -v t="$_ticket" -v h="$_head" -v keys="$_k10" '
      BEGIN { n = split(keys, K, "\037") }
      $1=="ts_epoch" { next }
      $3==t && $6==h { ok=0; if (n==0 || keys=="") ok=1; else for (i=1;i<=n;i++) if (K[i]!="" && $4==K[i]) ok=1; if (ok) latest=$7 }
      END { if (latest != "") print latest }' "$_vf" 2>/dev/null || true)"
    if [ -n "$_vlatest" ]; then [ "$_vlatest" = "pass" ]; return $?; fi
  fi
  # Legacy fallback: per-run last-run.txt verify=pass for repo+ticket.
  local _kf="" _lf="" _slug=""
  if [ -n "$_k10" ]; then
    printf '%s\n' "$_keys" | cut -f1 | while IFS= read -r _kf; do
      [ -n "$_kf" ] || continue
      _slug="$(printf '%s' "$_kf" | sed 's|/|__|g')"
      _lf="$_dir/runs/${_slug}__${_ticket}/last-run.txt"
      if [ -r "$_lf" ] && grep -q '^verify=pass ' "$_lf" 2>/dev/null; then exit 0; fi
    done; [ $? -eq 0 ] && return 0
    return 1
  fi
  for _lf in "$_dir"/runs/*__"$_ticket"/last-run.txt; do
    [ -r "$_lf" ] || continue
    grep -q '^verify=pass ' "$_lf" 2>/dev/null && return 0
  done
  return 1
}

_prgate_resolve_gh_bin() { # print resolved gh binary (prgate_fetch_detail resolution, P2-1 gating)
  # Internal assignments keep working: a GH_AGENT_BIN set in-shell but
  # NOT exported is a derived resolved var (pr-merge.sh
  # resolves GH_AGENT_BIN from its gated GH_AGENT read), not env input.
  # Env-origin candidates (exported GH_AGENT_BIN/GH_BIN/GH_AGENT) are
  # honored ONLY under ROLE_SCOPE_ALLOW_TESTS=1 (conf-lib
  # test_hook_allowed); production falls straight to the sibling.
  if [ -n "${GH_AGENT_BIN:-}" ] && ! export -p 2>/dev/null | grep -q 'declare -x GH_AGENT_BIN='; then
    printf '%s' "$GH_AGENT_BIN"; return 0
  fi
  if declare -F test_hook_allowed >/dev/null 2>&1 && test_hook_allowed; then
    printf '%s' "${GH_AGENT_BIN:-${GH_BIN:-${GH_AGENT:-$_PRGATE_DIR/gh-agent.sh}}}"
  else
    printf '%s' "$_PRGATE_DIR/gh-agent.sh"
  fi
}

_prgate_gh_bin() { # print gh-agent binary path (prgate_fetch_detail resolution)
  _prgate_resolve_gh_bin
}

prgate_default_branch() { # <owner/repo>: print default branch; rc1 when undeterminable
  # Primary: gh api repos/<o>/<r> --jq .default_branch. Fallback:
  # refs/remotes/origin/HEAD in the current repo (when inside one).
  local _repo="${1:-}" _bin="" _out=""
  [ -n "$_repo" ] || return 1
  _bin="$(_prgate_gh_bin)"
  _out="$("$_bin" api "repos/$_repo" --jq .default_branch 2>/dev/null)" || _out=""
  _out="$(printf '%s' "$_out" | head -n 1 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  case "$_out" in
    ''|*[!A-Za-z0-9._/-]*) ;;
    *) printf '%s\n' "$_out"; return 0 ;;
  esac
  # Fallback is repo-bound (S6 fix): origin/HEAD only counts when THIS
  # repo's origin remote resolves to the same owner/repo — an unrelated
  # checkout's HEAD must never spoof detection for another repo.
  local _remote=""
  _remote="$(git remote get-url origin 2>/dev/null || true)"
  _remote="${_remote%.git}"
  _remote="${_remote%/}"
  case "$_remote" in
    *://*) _remote="${_remote#*://*/}" ;;
    *@*:*) _remote="${_remote##*:}" ;;
  esac
  [ "$_remote" = "$_repo" ] || return 1
  _out="$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||')"
  [ -n "$_out" ] || return 1
  printf '%s\n' "$_out"
}

prgate_ruleset_covers() { # <owner/repo> <branch> [default-branch]: rc0 iff active ruleset covers branch
  # Fail-closed: missing gh/python3, transport failure, or unparseable
  # JSON all return 1 (merge call site refuses). A ruleset covers when
  # enforcement is exactly 'active', target is branch or absent,
  # conditions.ref_name.include contains refs/heads/<branch> (or the
  # literal token ~DEFAULT_BRANCH when <branch> IS the detected
  # default), and exclude does not contain refs/heads/<branch> (or
  # ~DEFAULT_BRANCH when <branch> is the default). include/exclude
  # must be lists of strings when present — string-typed or
  # mixed-member values make that ruleset non-covering.
  local _repo="${1:-}" _branch="${2:-}" _default="${3:-}" _bin="" _out=""
  [ -n "$_repo" ] && [ -n "$_branch" ] || return 1
  command -v python3 >/dev/null 2>&1 || return 1
  _bin="$(_prgate_gh_bin)"
  _out="$("$_bin" api "repos/$_repo/rulesets" 2>/dev/null)" || return 1
  [ -n "$_out" ] || return 1
  printf '%s' "$_out" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(1)
if not isinstance(data, list):
    sys.exit(1)
branch, default = sys.argv[1], sys.argv[2]
want = "refs/heads/" + branch
for rs in data:
    if not isinstance(rs, dict):
        continue
    if rs.get("enforcement") != "active":
        continue
    target = rs.get("target")
    if target is not None and target != "branch":
        continue
    conds = rs.get("conditions") or {}
    if not isinstance(conds, dict):
        continue
    ref_name = conds.get("ref_name") or {}
    if not isinstance(ref_name, dict):
        continue
    include = ref_name.get("include") or []
    exclude = ref_name.get("exclude") or []
    if not isinstance(include, list) or not all(isinstance(x, str) for x in include):
        continue
    if not isinstance(exclude, list) or not all(isinstance(x, str) for x in exclude):
        continue
    if want in exclude:
        continue
    if default and branch == default and "~DEFAULT_BRANCH" in exclude:
        continue
    if want in include:
        sys.exit(0)
    if default and branch == default and "~DEFAULT_BRANCH" in include:
        sys.exit(0)
sys.exit(1)
' "$_branch" "$_default"
}
