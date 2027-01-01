#!/usr/bin/env bash
# shellcheck shell=bash
# Shared workspace.conf readers (commented-form keys) + routing.json
# getters, sourced by kept bash scripts. Sourcing must stay side-effect
# free: function definitions only (plus the routing cache vars).

test_hook_allowed() { # rc0 iff ROLE_SCOPE_ALLOW_TESTS == 1 (exact)
  # Central gate for env hooks (sonnet-audit-2 P2-1, S4): the env vars
  # GH_AGENT_BIN, GH_BIN and GH_AGENT are honored ONLY under this flag; production
  # ignores them entirely and resolution falls straight to the sibling
  # the sibling default binary (never to a neighboring env candidate).
  # Internal assignments by scripts themselves (resolved vars, not env
  # input) are unaffected. GH_AGENT_ENV is deliberately NOT gated: it
  # is operator configuration (token-file location).
  [ "${ROLE_SCOPE_ALLOW_TESTS:-}" = "1" ]
}

conf_value() { # <file> <key>: last non-empty commented "# KEY=value", trimmed; empty if absent
  # First '=' splits key/value: values (shell commands) may contain
  # spaces and further '=' chars, preserved verbatim after the first '='.
  [ -r "$1" ] || return 0
  awk -v k="$2" '
    $0 ~ "^[[:space:]]*#[[:space:]]*" k "=" {
      v = substr($0, index($0, "=") + 1)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
      if (v != "") last = v
    }
    END { if (last != "") print last }
  ' "$1" 2>/dev/null
}

conf_value_local() { # <workspace.conf-path> <key>: local sibling wins, else tracked
  # Precedence: <dir-of-tracked>/workspace.local.conf (gitignored, 0600,
  # init-written) first — same commented-form parser, last non-empty
  # wins within the file — falling back to the tracked file when the
  # local value is empty/absent. #
  # mechanism itself is generic for any key (local-only overrides).
  _cvl_v="$(conf_value "$(dirname -- "$1")/workspace.local.conf" "$2")"
  if [ -z "$_cvl_v" ]; then
    _cvl_v="$(conf_value "$1" "$2")"
  fi
  printf '%s' "$_cvl_v"
}

conf_slug_of() { # <path|name>: basename uppercased, non-alnum -> '_'; empty input -> empty
  [ -n "$1" ] || return 0
  _cs_v="$(basename -- "$1" 2>/dev/null || printf '%s' "$1")"
  printf '%s' "$_cs_v" | tr '[:lower:]' '[:upper:]' | tr -c 'A-Z0-9' '_'
  printf '\n'
}

repo_slug_of() { # <dir>: unified repo slug — git-common-dir parent basename (linked worktree resolves to its main repo), else toplevel basename, else dir basename; empty input -> empty
  [ -n "$1" ] || return 0
  _rs_common="$(git -C "$1" rev-parse --git-common-dir 2>/dev/null)" || _rs_common=""
  _rs_v=""
  if [ -n "$_rs_common" ]; then
    case "$_rs_common" in
      /*) ;;
      *) _rs_common="$1/$_rs_common" ;;
    esac
    _rs_v="$(basename -- "$(dirname -- "$_rs_common")")"
  fi
  if [ -z "$_rs_v" ]; then
    _rs_top="$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" || _rs_top=""
    if [ -n "$_rs_top" ]; then
      _rs_v="$(basename -- "$_rs_top")"
    else
      _rs_v="$(basename -- "$1")"
    fi
  fi
  printf '%s\n' "$_rs_v"
}

workspace_slug() { # <root>: WORKSPACE_SLUG from conf, else basename(root)
  _ws_v="$(conf_value "$1/scripts/workspace.conf" WORKSPACE_SLUG)"
  if [ -z "$_ws_v" ]; then
    _ws_v="$(basename "$1")"
  fi
  printf '%s\n' "$_ws_v"
}

custom_providers() { # <root>: ALLOWED_PROVIDERS from conf (commented form)
  conf_value "$1/scripts/workspace.conf" ALLOWED_PROVIDERS
}

# --- Routing config getters (wave-3): routing.json is the ONLY home; missing/malformed = empty getters (fail-closed in callers). ---
_DR_ROUTING_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_DR_ROUTING_VALUE=""
_DR_CFG_LOADED_PATH=""
_DR_ROUTING_SCHEMA_OK=0
_DR_CFG_ORCH_PROVIDER=""
_DR_CFG_ORCH_MODEL=""
_DR_CFG_ORCH_VARIANT=""
_DR_CFG_MINIMAL_MODEL=""
_DR_CFG_FLAGSHIP_MODELS=""
_DR_CFG_ALLOWED_PROVIDERS=""
_DR_CFG_THINKING_VARIANT_MODELS=""
_DR_CFG_SMOKE_PROVIDER=""
_DR_CFG_SMOKE_MODEL=""

dr_routing_config_path() {
  printf '%s' "${ROUTING_JSON:-$_DR_ROUTING_DIR/../routing.json}"
}

# _dr_routing_load: first call per resolved path runs ONE jq (else ONE
# python3) that validates the schema exactly (orchestrator/smoke objects
# with non-empty STRING provider/model(/variant), minimal_profile_model a
# non-empty string, flagship_models / allowed_providers /
# thinking_variant_models non-empty lists of non-empty strings) and emits
# all nine fields TSV-joined. Invalid/missing config leaves every cached
# field empty and _DR_ROUTING_SCHEMA_OK=0. Later calls are cache hits.
_dr_routing_load() {
  local _cfg _v=""
  _cfg="$(dr_routing_config_path)"
  [ "$_cfg" = "$_DR_CFG_LOADED_PATH" ] && return 0
  _DR_CFG_LOADED_PATH="$_cfg"
  _DR_ROUTING_SCHEMA_OK=0
  _DR_CFG_ORCH_PROVIDER=""; _DR_CFG_ORCH_MODEL=""; _DR_CFG_ORCH_VARIANT=""
  _DR_CFG_MINIMAL_MODEL=""; _DR_CFG_FLAGSHIP_MODELS=""
  _DR_CFG_ALLOWED_PROVIDERS=""; _DR_CFG_THINKING_VARIANT_MODELS=""
  _DR_CFG_SMOKE_PROVIDER=""; _DR_CFG_SMOKE_MODEL=""
  [ -f "$_cfg" ] || return 0
  if command -v jq >/dev/null 2>&1; then
    _v="$(jq -r '
      if type == "object"
      and (.orchestrator | type == "object")
      and (.orchestrator.provider | type == "string" and length > 0)
      and (.orchestrator.model | type == "string" and length > 0)
      and (.orchestrator.variant | type == "string" and length > 0)
      and (.minimal_profile_model | type == "string" and length > 0)
      and (.flagship_models | type == "array" and length > 0 and all(type == "string" and length > 0))
      and (.allowed_providers | type == "array" and length > 0 and all(type == "string" and length > 0))
      and (.thinking_variant_models | type == "array" and length > 0 and all(type == "string" and length > 0))
      and (.smoke | type == "object")
      and (.smoke.provider | type == "string" and length > 0)
      and (.smoke.model | type == "string" and length > 0)
      then [
        .orchestrator.provider,
        .orchestrator.model,
        .orchestrator.variant,
        .minimal_profile_model,
        (.flagship_models | join(" ")),
        (.allowed_providers | join(" ")),
        (.thinking_variant_models | join(" ")),
        .smoke.provider,
        .smoke.model
      ] | @tsv
      else empty end
    ' "$_cfg" 2>/dev/null)" || _v=""
  elif command -v python3 >/dev/null 2>&1; then
    _v="$(python3 -c '
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    sys.exit(1)
def s(v):
    return isinstance(v, str) and bool(v)
def strs(v):
    return isinstance(v, list) and len(v) > 0 and all(s(x) for x in v)
o = d.get("orchestrator") if isinstance(d, dict) else None
sm = d.get("smoke") if isinstance(d, dict) else None
ok = (
    isinstance(d, dict)
    and isinstance(o, dict)
    and s(o.get("provider"))
    and s(o.get("model"))
    and s(o.get("variant"))
    and s(d.get("minimal_profile_model"))
    and strs(d.get("flagship_models"))
    and strs(d.get("allowed_providers"))
    and strs(d.get("thinking_variant_models"))
    and isinstance(sm, dict)
    and s(sm.get("provider"))
    and s(sm.get("model"))
)
if not ok:
    sys.exit(1)
print("\t".join([o["provider"], o["model"], o["variant"], d["minimal_profile_model"], " ".join(d["flagship_models"]), " ".join(d["allowed_providers"]), " ".join(d["thinking_variant_models"]), sm["provider"], sm["model"]]))
' "$_cfg" 2>/dev/null)" || _v=""
  fi
  [ -n "$_v" ] || return 0
  IFS=$'\t' read -r _DR_CFG_ORCH_PROVIDER _DR_CFG_ORCH_MODEL _DR_CFG_ORCH_VARIANT _DR_CFG_MINIMAL_MODEL _DR_CFG_FLAGSHIP_MODELS _DR_CFG_ALLOWED_PROVIDERS _DR_CFG_THINKING_VARIANT_MODELS _DR_CFG_SMOKE_PROVIDER _DR_CFG_SMOKE_MODEL <<< "$_v"
  _DR_ROUTING_SCHEMA_OK=1
  return 0
}

_dr_routing_schema_ok() {
  _dr_routing_load
  [ "$_DR_ROUTING_SCHEMA_OK" = "1" ]
}

# dr_routing_config_ok: 0 iff routing.json present, parseable, schema-valid
# and every required field non-empty. Silent (checker owns the message).
dr_routing_config_ok() {
  _dr_routing_load
  [ "$_DR_ROUTING_SCHEMA_OK" = "1" ] || return 1
  [ -n "$_DR_CFG_ORCH_PROVIDER" ] || return 1
  [ -n "$_DR_CFG_ORCH_MODEL" ] || return 1
  [ -n "$_DR_CFG_ORCH_VARIANT" ] || return 1
  [ -n "$_DR_CFG_MINIMAL_MODEL" ] || return 1
  [ -n "$_DR_CFG_FLAGSHIP_MODELS" ] || return 1
  [ -n "$_DR_CFG_ALLOWED_PROVIDERS" ] || return 1
  [ -n "$_DR_CFG_THINKING_VARIANT_MODELS" ] || return 1
  [ -n "$_DR_CFG_SMOKE_PROVIDER" ] || return 1
  [ -n "$_DR_CFG_SMOKE_MODEL" ] || return 1
  return 0
}

dr_routing_orchestrator_provider() {
  _dr_routing_load
  printf '%s' "$_DR_CFG_ORCH_PROVIDER"
}

dr_routing_orchestrator_model_id() {
  _dr_routing_load
  printf '%s' "$_DR_CFG_ORCH_MODEL"
}

dr_routing_orchestrator_model() { # full provider/model slug; "" if either half missing
  _dr_routing_load
  if [ -n "$_DR_CFG_ORCH_PROVIDER" ] && [ -n "$_DR_CFG_ORCH_MODEL" ]; then
    printf '%s/%s' "$_DR_CFG_ORCH_PROVIDER" "$_DR_CFG_ORCH_MODEL"
  fi
  return 0
}

dr_routing_orchestrator_variant() {
  _dr_routing_load
  printf '%s' "$_DR_CFG_ORCH_VARIANT"
}

dr_routing_minimal_profile_model() {
  _dr_routing_load
  printf '%s' "$_DR_CFG_MINIMAL_MODEL"
}

dr_routing_flagship_models() { # space-separated case-insensitive patterns
  _dr_routing_load
  printf '%s' "$_DR_CFG_FLAGSHIP_MODELS"
}

dr_routing_allowed_providers() { # space-separated provider ids
  _dr_routing_load
  printf '%s' "$_DR_CFG_ALLOWED_PROVIDERS"
}

dr_routing_thinking_variant_models() { # space-separated model patterns requiring the thinking variant
  _dr_routing_load
  printf '%s' "$_DR_CFG_THINKING_VARIANT_MODELS"
}

dr_routing_smoke_model() { # full provider/model of the free smoke exception; "" if either half missing
  _dr_routing_load
  if [ -n "$_DR_CFG_SMOKE_PROVIDER" ] && [ -n "$_DR_CFG_SMOKE_MODEL" ]; then
    printf '%s/%s' "$_DR_CFG_SMOKE_PROVIDER" "$_DR_CFG_SMOKE_MODEL"
  fi
  return 0
}

dr_model_family() {
  local _m="${1:-}" _lower _id
  # S3) so family derivation sees the bare model: without this, a
  # no-hyphen model like 'plainmodel (unverified)' derives family
  # 'plainmodel (unverified)' instead of 'plainmodel'.
  _m="${_m% (unverified)}"
  _lower="$(printf '%s' "$_m" | tr 'A-Z' 'a-z')"
  case "$_lower" in
    *muse*) printf '%s' muse; return 0 ;;
    *gemini*) printf '%s' google; return 0 ;;
    *claude*) printf '%s' anthropic; return 0 ;;
    *step-5*) printf '%s' stepfun; return 0 ;;
    *minimax*) printf '%s' minimax; return 0 ;;
    *deepseek*) printf '%s' deepseek; return 0 ;;
    *glm*) printf '%s' glm; return 0 ;;
    *kimi*) printf '%s' moonshot; return 0 ;;
  esac
  _id="${_lower##*/}"
  case "$_id" in
    *"-"*) printf '%s' "${_id%%-*}" ;;
    *) printf '%s' "$_id" ;;
  esac
}

dr_needs_reason() {
  local _lower _pat _pats _pat_lower
  _lower="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"
  _dr_routing_load
  _pats="$_DR_CFG_FLAGSHIP_MODELS"
  for _pat in $_pats; do
    _pat_lower="$(printf '%s' "$_pat" | tr '[:upper:]' '[:lower:]')"
    case "$_lower" in
      *"$_pat_lower"*) printf '1\n'; return 0 ;;
    esac
  done
  case "$1" in
    architect|architect-*) printf '1\n' ;;
    *) printf '0\n' ;;
  esac
  return 0
}
