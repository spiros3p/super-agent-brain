#!/usr/bin/env bash
# Create a PR and append the agents/models provenance footer.
# Usage: pr-create.sh --repo owner/repo --base dev --head opencode/x \
#   --title "..." --body "..." [--reviewer "..."] [--role build|designer|tester]
#   [--builder-dsh "<model>"]
# Builder is "opencode / <agent> / <model>" from OPENCODE_AGENT/OPENCODE_MODEL,
# or --builder-dsh/DSH_BUILDER_MODEL for brain-only PRs ("dsh / orchestrator /
# <model>"), which additionally requires every file changed on HEAD vs
# origin/<base> to be allowlisted brain markdown (root *.md except INIT.md and
# TICKETS.md case-insensitively; DECISIONS/, HANDOFF/, INCIDENTS/,
# .agents/skills/ only *.md; renames/copies check both old and new paths;
# empty/truncated lists, symlinks (120000), submodules (160000), and
# non-regular modes fail closed).
# Anything else fails closed. File lists use -z/NUL output with CR/newline
# refused before newline-splitting (fail closed).
set -Eeuo pipefail
trap 'echo "[ERR] line $LINENO: $BASH_COMMAND" >&2' ERR
ROOT="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
. "$ROOT/brain-builder-scope.sh"
# shellcheck disable=SC1091
. "$ROOT/role-scope.sh"
# shellcheck source=dispatch-rules.sh
. "$ROOT/dispatch-rules.sh"
REPO=""; BASE=""; HEAD=""; TITLE=""; BODY=""; REVIEWER="${PR_REVIEWER:-none yet}"; DSH_MODEL=""; DSH_REQ=0
ROLE="${OPENCODE_ROLE:-build}"; ROLE_SET=0
[ -n "${OPENCODE_ROLE:-}" ] && ROLE_SET=1
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) [ $# -ge 2 ] || { echo "pr-create: --repo needs a value" >&2; exit 64; }; REPO="$2"; shift 2 ;;
    --base) [ $# -ge 2 ] || { echo "pr-create: --base needs a value" >&2; exit 64; }; BASE="$2"; shift 2 ;;
    --head) [ $# -ge 2 ] || { echo "pr-create: --head needs a value" >&2; exit 64; }; HEAD="$2"; shift 2 ;;
    --title) [ $# -ge 2 ] || { echo "pr-create: --title needs a value" >&2; exit 64; }; TITLE="$2"; shift 2 ;;
    --body) [ $# -ge 2 ] || { echo "pr-create: --body needs a value" >&2; exit 64; }; BODY="$2"; shift 2 ;;
    --reviewer) [ $# -ge 2 ] || { echo "pr-create: --reviewer needs a value" >&2; exit 64; }; REVIEWER="$2"; shift 2 ;;
    --builder-dsh) [ $# -ge 2 ] || { echo "pr-create: --builder-dsh needs a value" >&2; exit 64; }; DSH_MODEL="$2"; DSH_REQ=1; shift 2 ;;
    --role) [ $# -ge 2 ] || { echo "pr-create: --role needs a value" >&2; exit 64; }; ROLE="$2"; ROLE_SET=1; shift 2 ;;
    *) echo "pr-create: unknown arg $1" >&2; exit 64 ;;
  esac
done
[ -n "$REPO" ] && [ -n "$BASE" ] && [ -n "$HEAD" ] && [ -n "$TITLE" ] && [ -n "$BODY" ] || {
  echo "pr-create: repo, base, head, title, body are required" >&2; exit 64;
}
if [ "$DSH_REQ" != "1" ] && [ -n "${DSH_BUILDER_MODEL+set}" ]; then
  # Env is honored only when the opencode executor vars are NOT set. An
  # executor environment exporting DSH_BUILDER_MODEL alongside OPENCODE_AGENT /
  # OPENCODE_MODEL would otherwise silently stamp a brain-only PR as
  # "dsh / orchestrator": refuse that ambiguity. Use --builder-dsh for the
  # explicit brain-only path (it wins even with opencode vars set).
  if [ -n "${OPENCODE_AGENT:-}" ] || [ -n "${OPENCODE_MODEL:-}" ]; then
    echo "pr-create: DSH_BUILDER_MODEL and OPENCODE_AGENT/OPENCODE_MODEL are both set (ambiguous builder; unset DSH_BUILDER_MODEL for executor PRs, or pass --builder-dsh for brain-only PRs)" >&2
    exit 64
  fi
  # An explicitly empty env model is refused below, never silently treated as unset.
  DSH_MODEL="$DSH_BUILDER_MODEL"; DSH_REQ=1
fi
ORCH_YML="$ROOT/../dsh/models/orchestrator.yml"
DEF_PROV="$(sed -n 's/^[[:space:]]*provider:[[:space:]]*//p' "$ORCH_YML" 2>/dev/null | head -n1 || true)"
DEF_MOD="$(sed -n 's/^[[:space:]]*model:[[:space:]]*//p' "$ORCH_YML" 2>/dev/null | head -n1 || true)"
DEF_EFF="$(sed -n 's/^[[:space:]]*reasoningEffort:[[:space:]]*//p' "$ORCH_YML" 2>/dev/null | head -n1 || true)"
# Orchestrator slug resolution: env > routing.json (single home) > dsh
# orchestrator.yml > dispatch-rules.sh getter (returns empty on
# missing/malformed config; no built-in fallback defaults). Raw reads
# distinguish config-absent (fall through to yml) from config-present.
_dr_routing_raw '.orchestrator.provider // ""' '(d.get("orchestrator") or {}).get("provider") or ""'
_RP="$_DR_ROUTING_VALUE"
_dr_routing_raw '.orchestrator.model // ""' '(d.get("orchestrator") or {}).get("model") or ""'
_RM="$_DR_ROUTING_VALUE"
_dr_routing_raw '.orchestrator.variant // ""' '(d.get("orchestrator") or {}).get("variant") or ""'
_RV="$_DR_ROUTING_VALUE"
_CFG_MODEL=""
if [ -n "$_RP" ] && [ -n "$_RM" ]; then
  _CFG_MODEL="$_RP/$_RM"
fi
ORCH_MODEL="${OPENCODE_ORCHESTRATOR_MODEL:-$_CFG_MODEL}"
ORCH_MODEL="${ORCH_MODEL# }"
if [ -z "$ORCH_MODEL" ] && [ -n "$DEF_PROV" ] && [ -n "$DEF_MOD" ]; then
  ORCH_MODEL="$DEF_PROV/$DEF_MOD"
fi
ORCH_MODEL="${ORCH_MODEL:-$(dr_routing_orchestrator_model)}"
if [ -n "${OPENCODE_ORCHESTRATOR_VARIANT:-}" ]; then
  ORCH_VARIANT="$OPENCODE_ORCHESTRATOR_VARIANT"
elif [ -n "$_RV" ]; then
  ORCH_VARIANT="$_RV"
elif [ -n "$DEF_EFF" ]; then
  ORCH_VARIANT="$DEF_EFF"
else
  ORCH_VARIANT="$(dr_routing_orchestrator_variant)"
fi
TICKET="${OPENCODE_TICKET:-${PR_TICKET:-}}"

dsh_scope_check() { # <base>: fail closed unless HEAD-vs-origin/<base> files are all brain markdown
  _dsc_mb="$(git merge-base "refs/remotes/origin/$1" HEAD 2>/dev/null)" || {
    echo "pr-create: dsh builder: no merge-base for origin/$1 and HEAD (fetch first?)" >&2; return 1; }
  # Capture git output into a variable/file BEFORE piping so a git failure is
  # reported as "git diff failed", not "empty file list" (fail closed either way).
  _dsc_tmp="$(mktemp)" || { echo "pr-create: dsh builder: git diff failed" >&2; return 1; }
  if ! git diff --name-only -z "$_dsc_mb" HEAD >"$_dsc_tmp" 2>/dev/null; then
    rm -f "$_dsc_tmp"
    echo "pr-create: dsh builder: git diff failed" >&2; return 1
  fi
  # Refuse CR/newline in paths BEFORE newline-splitting (fail closed).
  # Raw -z uses NUL separators, so any CR byte is a CR inside a path.
  _dsc_cr="$(tr -cd '\r' <"$_dsc_tmp" | wc -c)"; _dsc_cr="$(printf '%s' "$_dsc_cr" | tr -d ' ')"
  if [ "$_dsc_cr" -gt 0 ]; then
    rm -f "$_dsc_tmp"
    echo "pr-create: dsh builder refused: CR in path (fail closed)" >&2; return 1
  fi
  if zfile_has_cr_or_lf "$_dsc_tmp"; then
    rm -f "$_dsc_tmp"
    echo "pr-create: dsh builder refused: CR/newline in path (fail closed)" >&2; return 1
  fi
  _dsc_nul="$(tr -cd '\0' <"$_dsc_tmp" | wc -c)"
  _dsc_nul="$(printf '%s' "$_dsc_nul" | tr -d ' ')"
  _dsc_files="$(tr '\0' '\n' <"$_dsc_tmp")"
  rm -f "$_dsc_tmp"
  if [ -n "$_dsc_files" ]; then
    _dsc_nl="$(printf '%s\n' "$_dsc_files" | tr -cd '\n' | wc -c)"
    _dsc_nl="$(printf '%s' "$_dsc_nl" | tr -d ' ')"
    # Each NUL becomes one newline; more newlines means an embedded newline split one path.
    if [ "$_dsc_nl" -gt "$_dsc_nul" ]; then
      echo "pr-create: dsh builder refused: newline in path (fail closed)" >&2; return 1
    fi
  fi
  # Renames/copies: old paths must be scope-checked too (git --name-only lists the new name).
  # -z parsing: quoted non-ASCII/special names never hide an old path.
  _dsc_olds="$(git_old_paths "$_dsc_mb" HEAD)" || {
    echo "pr-create: dsh builder refused: malformed rename output (fail closed)" >&2; return 1; }
  _dsc_all="$(printf '%s\n%s' "$_dsc_files" "$_dsc_olds" | grep -v '^$' || true)"
  if [ -z "$_dsc_all" ]; then
    echo "pr-create: dsh builder refused: empty file list (fail closed)" >&2
    return 1
  fi
  _dsc_bad="$(printf '%s\n' "$_dsc_all" | brain_scope_offenders)"
  if [ -n "$_dsc_bad" ]; then
    echo "pr-create: dsh builder refused: out-of-scope files: $(printf '%s' "$_dsc_bad" | tr '\n' ' ')" >&2
    return 1
  fi
  # Symlink (120000) / submodule (160000) / non-regular modes at allowlisted
  # paths could point outside: HEAD modes must be 100644/100755; missing
  # (deleted) entries skip.
  _dsc_mode_bad="$(printf '%s\n' "$_dsc_files" | while IFS= read -r _dsc_f || [ -n "${_dsc_f:-}" ]; do
    [ -z "${_dsc_f:-}" ] && continue
    _dsc_entry="$(git ls-tree HEAD -- "$_dsc_f" 2>/dev/null || true)"
    [ -z "$_dsc_entry" ] && continue
    _dsc_mode="$(printf '%s' "$_dsc_entry" | awk '{print $1}')"
    brain_mode_allowed "$_dsc_mode" || printf '%s\n' "$_dsc_f"
  done)"
  if [ -n "$_dsc_mode_bad" ]; then
    echo "pr-create: dsh builder refused: non-regular file modes: $(printf '%s' "$_dsc_mode_bad" | tr '\n' ' ')" >&2
    return 1
  fi
  return 0
}

role_scope_check() { # <base>: fail closed on role scope gate (designer/tester/build_forbidden)
  # Brain-only (dsh) PRs are dominated by dsh_scope_check (markdown allowlist);
  # the role gate still applies at merge/audit against the base-ref config.
  if [ "$DSH_REQ" = "1" ]; then
    return 0
  fi
  _rsc_base="$1"
  _rsc_cfg=""
  _rsc_tmpcfg=""
  if role_scope_test_overrides_ok && [ -n "${ROLE_SCOPE_CONFIG:-}" ]; then
    _rsc_cfg="$ROLE_SCOPE_CONFIG"
  else
    # Base-ref config (origin/<base>) ONLY, never the PR head/working tree:
    # a PR cannot weaken its own gate. Missing base config fails closed
    # (first gate-introducing PR is owner-merged; see ADR-011).
    _rsc_tmpcfg="$(mktemp)" || { echo "pr-create: role $ROLE: cannot resolve base config (fail closed)" >&2; return 1; }
    if git show "refs/remotes/origin/$_rsc_base:.opencode-scope.json" >"$_rsc_tmpcfg" 2>/dev/null && [ -s "$_rsc_tmpcfg" ]; then
      _rsc_cfg="$_rsc_tmpcfg"
    else
      rm -f "$_rsc_tmpcfg"; _rsc_tmpcfg=""
      echo "pr-create: role $ROLE refused: no .opencode-scope.json on origin/$_rsc_base (fail closed; fetch first or land the config)" >&2
      return 1
    fi
  fi
  # Template platform exception only: a VALID config with empty
  # build_forbidden (requires "platform": true) leaves build unrestricted;
  # skip the diff. Missing/invalid config fails closed via offenders below.
  if [ "$ROLE" = "build" ] && role_scope_config_ok "$_rsc_cfg" && [ -z "$(role_patterns "$_rsc_cfg" build_forbidden)" ]; then
    [ -z "$_rsc_tmpcfg" ] || rm -f "$_rsc_tmpcfg"
    # Platform short-circuit still refuses non-regular modes when a diff is
    # available (merge/audit re-check unconditionally).
    _rsc_pmb="$(git merge-base "refs/remotes/origin/$_rsc_base" HEAD 2>/dev/null || true)"
    if [ -z "$_rsc_pmb" ]; then
      echo "pr-create: role $ROLE refused: platform mode check cannot diff origin/$_rsc_base (fail closed)" >&2
      return 1
    fi
    _rsc_ptmp="$(mktemp)" || { echo "pr-create: role $ROLE refused: platform mode check diff failed (fail closed)" >&2; return 1; }
    if ! git diff --name-only -z "$_rsc_pmb" HEAD >"$_rsc_ptmp" 2>/dev/null; then
      rm -f "$_rsc_ptmp"
      echo "pr-create: role $ROLE refused: platform mode check diff failed (fail closed)" >&2; return 1
    fi
    _rsc_pcr="$(tr -cd '\r' <"$_rsc_ptmp" | wc -c)"; _rsc_pcr="$(printf '%s' "$_rsc_pcr" | tr -d ' ')"
    if [ "$_rsc_pcr" -gt 0 ]; then
      rm -f "$_rsc_ptmp"
      echo "pr-create: role $ROLE refused: CR in path (fail closed)" >&2; return 1
    fi
    if zfile_has_cr_or_lf "$_rsc_ptmp"; then
      rm -f "$_rsc_ptmp"
      echo "pr-create: role $ROLE refused: CR/newline in path (fail closed)" >&2; return 1
    fi
    _rsc_pnul="$(tr -cd '\0' <"$_rsc_ptmp" | wc -c)"; _rsc_pnul="$(printf '%s' "$_rsc_pnul" | tr -d ' ')"
    _rsc_pfiles="$(tr '\0' '\n' <"$_rsc_ptmp")"
    rm -f "$_rsc_ptmp"
    if [ -z "$(printf '%s' "$_rsc_pfiles" | tr -d '\n')" ]; then
      echo "pr-create: role $ROLE refused: empty file list (fail closed)" >&2; return 1
    fi
    if [ -n "$_rsc_pfiles" ]; then
      _rsc_pnl="$(printf '%s\n' "$_rsc_pfiles" | tr -cd '\n' | wc -c)"; _rsc_pnl="$(printf '%s' "$_rsc_pnl" | tr -d ' ')"
      if [ "$_rsc_pnl" -gt "$_rsc_pnul" ]; then
        echo "pr-create: role $ROLE refused: newline in path (fail closed)" >&2; return 1
      fi
    fi
    if true; then
      _rsc_pbad="$(printf '%s\n' "$_rsc_pfiles" | while IFS= read -r _rsc_pf || [ -n "${_rsc_pf:-}" ]; do
        [ -z "${_rsc_pf:-}" ] && continue
        _rsc_pentry="$(git ls-tree HEAD -- "$_rsc_pf" 2>/dev/null || true)"
        [ -z "$_rsc_pentry" ] && continue
        _rsc_pmode="$(printf '%s' "$_rsc_pentry" | awk '{print $1}')"
        brain_mode_allowed "$_rsc_pmode" || printf '%s\n' "$_rsc_pf"
      done)"
      if [ -n "$_rsc_pbad" ]; then
        echo "pr-create: role $ROLE refused: non-regular file modes: $(printf '%s' "$_rsc_pbad" | tr '\n' ' ')" >&2
        return 1
      fi
    fi
    return 0
  fi
  _rsc_mb="$(git merge-base "refs/remotes/origin/$_rsc_base" HEAD 2>/dev/null)" || {
    echo "pr-create: role $ROLE: no merge-base for origin/$_rsc_base and HEAD (fetch first?)" >&2; return 1; }
  _rsc_tmp="$(mktemp)" || { echo "pr-create: role $ROLE: git diff failed" >&2; return 1; }
  if ! git diff --name-only -z "$_rsc_mb" HEAD >"$_rsc_tmp" 2>/dev/null; then
    rm -f "$_rsc_tmp"
    echo "pr-create: role $ROLE: git diff failed" >&2; return 1
  fi
  _rsc_cr="$(tr -cd '\r' <"$_rsc_tmp" | wc -c)"; _rsc_cr="$(printf '%s' "$_rsc_cr" | tr -d ' ')"
  if [ "$_rsc_cr" -gt 0 ]; then
    rm -f "$_rsc_tmp"
    echo "pr-create: role $ROLE refused: CR in path (fail closed)" >&2; return 1
  fi
  if zfile_has_cr_or_lf "$_rsc_tmp"; then
    rm -f "$_rsc_tmp"
    echo "pr-create: role $ROLE refused: CR/newline in path (fail closed)" >&2; return 1
  fi
  _rsc_nul="$(tr -cd '\0' <"$_rsc_tmp" | wc -c)"; _rsc_nul="$(printf '%s' "$_rsc_nul" | tr -d ' ')"
  _rsc_files="$(tr '\0' '\n' <"$_rsc_tmp")"
  rm -f "$_rsc_tmp"
  if [ -n "$_rsc_files" ]; then
    _rsc_nl="$(printf '%s\n' "$_rsc_files" | tr -cd '\n' | wc -c)"; _rsc_nl="$(printf '%s' "$_rsc_nl" | tr -d ' ')"
    if [ "$_rsc_nl" -gt "$_rsc_nul" ]; then
      echo "pr-create: role $ROLE refused: newline in path (fail closed)" >&2; return 1
    fi
  fi
  _rsc_olds="$(git_old_paths "$_rsc_mb" HEAD)" || {
    echo "pr-create: role $ROLE refused: malformed rename output (fail closed)" >&2
    [ -z "$_rsc_tmpcfg" ] || rm -f "$_rsc_tmpcfg"; return 1; }
  _rsc_all="$(printf '%s\n%s' "$_rsc_files" "$_rsc_olds" | grep -v '^$' || true)"
  if [ -z "$_rsc_all" ]; then
    echo "pr-create: role $ROLE refused: empty file list (fail closed)" >&2
    [ -z "$_rsc_tmpcfg" ] || rm -f "$_rsc_tmpcfg"; return 1
  fi
  _rsc_verdicts="$(verdict_file_default "$(role_state_dir "$ROOT/../.opencode-exec")")"
  _rsc_bad="$(printf '%s\n' "$_rsc_all" | role_scope_offenders "$_rsc_cfg" "$ROLE" "$TICKET" "$_rsc_verdicts")"
  [ -z "$_rsc_tmpcfg" ] || rm -f "$_rsc_tmpcfg"
  if [ -n "$_rsc_bad" ]; then
    echo "pr-create: role $ROLE refused: out-of-scope files: $(printf '%s' "$_rsc_bad" | tr '\n' ' ')" >&2
    return 1
  fi
  # Non-regular modes (symlink 120000 / gitlink 160000) refused for every role:
  # a designer symlink into src/ must not smuggle code past the extension gate.
  _rsc_mode_bad="$(printf '%s\n' "$_rsc_all" | while IFS= read -r _rsc_f || [ -n "${_rsc_f:-}" ]; do
    [ -z "${_rsc_f:-}" ] && continue
    _rsc_entry="$(git ls-tree HEAD -- "$_rsc_f" 2>/dev/null || true)"
    [ -z "$_rsc_entry" ] && continue
    _rsc_mode="$(printf '%s' "$_rsc_entry" | awk '{print $1}')"
    brain_mode_allowed "$_rsc_mode" || printf '%s\n' "$_rsc_f"
  done)"
  if [ -n "$_rsc_mode_bad" ]; then
    echo "pr-create: role $ROLE refused: non-regular file modes: $(printf '%s' "$_rsc_mode_bad" | tr '\n' ' ')" >&2
    return 1
  fi
  return 0
}

# Role is lane-derived: OPENCODE_LANE wins; an explicit --role/OPENCODE_ROLE
# that disagrees with the lane is refused (no silent designer-as-build).
if [ -n "${OPENCODE_LANE:-}" ]; then
  _derived_role="$(role_lane_to_role "$OPENCODE_LANE")"
  if [ "$ROLE_SET" = "1" ] && [ "$ROLE" != "$_derived_role" ]; then
    echo "pr-create: --role '$ROLE' disagrees with OPENCODE_LANE '$OPENCODE_LANE' (derived role '$_derived_role'); unset --role or fix the lane" >&2
    exit 64
  fi
  ROLE="$_derived_role"
elif [ "$ROLE" = "designer" ] || [ "$ROLE" = "tester" ]; then
  # Editing roles are lane-bound: never stamp designer/tester from a bare
  # --role in an unlaned (e.g. build) environment.
  echo "pr-create: refusing --role $ROLE without OPENCODE_LANE (designer/tester PRs must come from their lane; got lane unset)" >&2
  exit 64
fi
role_name_ok "$ROLE" || { echo "pr-create: --role must be build|designer|tester (got: '$ROLE')" >&2; exit 64; }

if [ "$DSH_REQ" = "1" ]; then
  # Empty (or whitespace-only) model is refused, never treated as set-and-valid.
  if [ -z "${DSH_MODEL:-}" ] || [ -z "$(printf '%s' "$DSH_MODEL" | tr -d '[:space:]')" ]; then
    echo "pr-create: dsh builder refused: model must be non-empty (got: '${DSH_MODEL:-}')" >&2
    exit 1
  fi
  BUILDER="dsh / orchestrator / ${DSH_MODEL}"
  if ! builder_is_dsh "$BUILDER"; then
    echo "pr-create: dsh builder refused: model must be non-empty (got: '${DSH_MODEL}')" >&2
    exit 1
  fi
  dsh_scope_check "$BASE" || exit 1
else
  if [ -z "${OPENCODE_AGENT:-}" ] || [ -z "${OPENCODE_MODEL:-}" ]; then
    echo "pr-create: OPENCODE_AGENT and OPENCODE_MODEL are required (both must be set)" >&2
    exit 64
  fi
  BUILDER="opencode / ${OPENCODE_AGENT} / ${OPENCODE_MODEL}"
fi
# Fail closed on an unresolved ticket: stamping 'Ticket: not recorded'
# mints a PR that can never merge (merge requires the ticket in the
# dispatch log). The executor wrapper exports OPENCODE_TICKET; manual
# (dsh brain-only) runs must set OPENCODE_TICKET or PR_TICKET explicitly.
if [ -z "$(printf '%s' "$TICKET" | tr -d '[:space:]')" ] || [ "$TICKET" = "not recorded" ]; then
  echo "pr-create: ticket unresolved (set OPENCODE_TICKET or PR_TICKET); refusing to stamp 'Ticket: not recorded'" >&2
  exit 64
fi
role_scope_check "$BASE" || exit 1


FOOTER="

---

## Agents & models

- Orchestrator: dsh / ${ORCH_MODEL} (${ORCH_VARIANT})
- Builder: ${BUILDER}
- Role: ${ROLE}
- Reviewer: ${REVIEWER}
- Ticket: ${TICKET}
"
case "$BODY" in
  *"## Agents & models"*)
    if printf '%s' "$BODY" | footer_has_duplicates; then
      echo "pr-create: existing footer has duplicate Builder/Role/Ticket/Reviewer lines (fail closed)" >&2
      exit 1
    fi
    EXIST_BUILDER="$(printf '%s' "$BODY" | footer_value_of Builder)"
    EXIST_ROLE="$(printf '%s' "$BODY" | footer_value_of Role)"
    EXIST_TICKET="$(printf '%s' "$BODY" | footer_value_of Ticket)"
    if ! builder_ok "$EXIST_BUILDER"; then
      echo "pr-create: existing footer has bad Builder: '$EXIST_BUILDER' (want 'opencode / <agent> / <model>' or brain-only 'dsh / orchestrator / <model>')" >&2
      exit 1
    fi
    if builder_is_dsh "$EXIST_BUILDER"; then
      dsh_scope_check "$BASE" || exit 1
    fi
    if [ -z "$EXIST_ROLE" ]; then
      echo "pr-create: existing footer lacks a Role line (fail closed; add '- Role: $ROLE')" >&2
      exit 1
    fi
    if [ "$EXIST_ROLE" != "$ROLE" ]; then
      echo "pr-create: existing footer Role '$EXIST_ROLE' does not match requested role '$ROLE'" >&2
      exit 1
    fi
    if [ "$EXIST_TICKET" != "$TICKET" ]; then
      echo "pr-create: existing footer Ticket '$EXIST_TICKET' does not match OPENCODE_TICKET '$TICKET'" >&2
      exit 1
    fi
    FULL_BODY="$BODY" ;;
  *) FULL_BODY="${BODY}${FOOTER}" ;;
esac
# Gated env hooks (sonnet-audit-2 P2-1): pull in conf-lib's
# test_hook_allowed when absent (side-effect free; guarded for copies
# without conf-lib beside this file, where hooks stay ignored).
if ! declare -F test_hook_allowed >/dev/null 2>&1 && [ -f "$ROOT/conf-lib.sh" ]; then
  # shellcheck disable=SC1091
  . "$ROOT/conf-lib.sh"
fi
# Gated env hook (P2-1): GH_AGENT honored only under
# ROLE_SCOPE_ALLOW_TESTS=1 (test_hook_allowed); else sibling default.
_env_gh_agent="${GH_AGENT:-}"
GH_AGENT="$ROOT/gh-agent.sh"
if declare -F test_hook_allowed >/dev/null 2>&1 && test_hook_allowed && [ -n "$_env_gh_agent" ]; then
  GH_AGENT="$_env_gh_agent"
fi
exec "$GH_AGENT" pr create --repo "$REPO" --base "$BASE" --head "$HEAD" --title "$TITLE" --body "$FULL_BODY"
