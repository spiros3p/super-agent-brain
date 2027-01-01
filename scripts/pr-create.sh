#!/usr/bin/env bash
# Create a PR and append the agents/models provenance footer.
# Usage: pr-create.sh --repo owner/repo --base dev --head opencode/x \
#   --title "..." --body "..." [--reviewer "..."] [--role build|designer|tester]
#   [--builder-dsh "<model>"]
# Builder is "opencode / <agent> / <model>" from OPENCODE_AGENT/OPENCODE_MODEL,
# or --builder-dsh/DSH_BUILDER_MODEL for brain-only PRs ("dsh / orchestrator /
# <model>"). Step 8a deleted the path-scope gates; only footer/builder
# stamp validity is checked here.
set -Eeuo pipefail
trap 'echo "[ERR] line $LINENO: $BASH_COMMAND" >&2' ERR
ROOT="$(cd "$(dirname "$0")" && pwd)"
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
