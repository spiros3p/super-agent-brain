#!/usr/bin/env bash
# shellcheck shell=bash
# dispatch-rules.sh - shared dispatch validations for dispatch-guard.sh,
# opencode-exec.sh and remote-opencode-exec.sh. Sourced only: function
# definitions, no exec side effects. Each check prints "<prefix> <msg>" to
# stderr and returns 64 on refusal; the caller decides how to exit (guard
# fail() and exec die() exit 64, remote exits/returns 64 inline). Callers
# invoke the checks in their historical order, so multi-failure precedence
# is unchanged.
#
# Intentional differences (copies had diverged; each caller keeps its own):
#   caller  difference                                                        why
#   guard   no variant '#' check, no TSV whitespace check on lane/model/     guard never used variant; its
#           variant                                                           PASS line carries no TSV row
#   exec    variant '#' check + lane/model/variant TSV whitespace/cntrl      exec writes the TSV log/last-run,
#           check (dr_variant_hash_ok/dr_tsv_safe_ok, exec-only)              so columns must be tab-safe
#   exec    review-lane refusal message carries ": review runs need          scoped-review protocol owned by
#           --task-class review" suffix; Scope: check stays in exec         exec (interleaved, see caller)
#   remote  model messages use "(got '<m>')" form; missing-reason message    remote diagnostics quote the raw
#           lacks "(use --lane build first)"; extraneous-reason message     --model flag; remote checks reason
#           lacks the "reason only for ..." suffix                         presence BEFORE task-class checks
#   guard/  agent check position differs: guard after model shape, exec      historical order preserved by the
#   exec    before it (dr_agent_ok is a separate call in each caller)        call sites, not unified here
#   remote  no review/designer/tester pairing (lane allowlist stays in       remote forbids those lanes outright
#           remote-opencode-exec.sh); no agent check here                    (lane file read happens later)

# --- Routing config: routing.json (repo root) is the single home ----------
# Orchestrator slug, verified-minimal model, flagship patterns, allowed
# providers and the free smoke exception live ONLY in routing.json. Read
# order: jq if present, else python3, else built-in fallback defaults below.
# fallback mirrors routing.json (identical values, one block, this lib only).
# Runtime callers degrade to the fallback defaults with a one-time stderr
# note; scripts/check-model-routing.sh FAILs when routing.json is missing or
# malformed (the fail-closed gate). ROUTING_JSON env overrides the path
# (test seam). Config path derives from this file's dir (scripts/../).
_DR_ROUTING_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_DR_ROUTING_VALUE=""
_DR_ROUTING_NOTED=0
# fallback mirrors routing.json
_DR_FB_ORCH_PROVIDER="opencode-go"
_DR_FB_ORCH_MODEL="deepseek-v4.1-flash"
_DR_FB_ORCH_VARIANT="high"
_DR_FB_MINIMAL_MODEL="opencode-go/deepseek-v4.1-flash"
_DR_FB_FLAGSHIP_MODELS="gemini-4-argon"
_DR_FB_ALLOWED_PROVIDERS="opencode-go nvidia"
_DR_FB_SMOKE_PROVIDER="opencode"
_DR_FB_SMOKE_MODEL="deepseek-v4.1-flash-free"
_DR_FB_THINKING_VARIANT_MODELS="minimax-m3.1-flash"

dr_routing_config_path() {
  printf '%s' "${ROUTING_JSON:-$_DR_ROUTING_DIR/../routing.json}"
}

dr_routing_note_fallback() {
  [ "$_DR_ROUTING_NOTED" = "1" ] && return 0
  _DR_ROUTING_NOTED=1
  echo "dispatch-rules: routing.json unavailable; using built-in fallback defaults (fallback mirrors routing.json)" >&2
}

# _dr_routing_schema_ok: 0 iff routing.json matches the schema exactly:
# orchestrator/smoke objects with non-empty STRING provider/model(/variant),
# minimal_profile_model a non-empty string, and flagship_models /
# allowed_providers / thinking_variant_models non-empty lists of non-empty
# strings. Validated explicitly on BOTH the jq and python3 paths before any
# getter trusts the file (a string flagship_models joined char-by-char by
# python, or numeric scalars stringified by jq, must fail identically).
_dr_routing_schema_ok() {
  local _cfg
  _cfg="$(dr_routing_config_path)"
  [ -f "$_cfg" ] || return 1
  if command -v jq >/dev/null 2>&1; then
    jq -e '
      type == "object"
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
    ' "$_cfg" >/dev/null 2>&1 && return 0
    return 1
  elif command -v python3 >/dev/null 2>&1; then
    python3 - "$_cfg" >/dev/null 2>&1 <<'PY'
import json
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        d = json.load(fh)
except (OSError, ValueError):
    sys.exit(1)


def s(v):
    return isinstance(v, str) and bool(v)


def strs(v):
    return isinstance(v, list) and len(v) > 0 and all(s(x) for x in v)


orch = d.get("orchestrator") if isinstance(d, dict) else None
smoke = d.get("smoke") if isinstance(d, dict) else None
ok = (
    isinstance(d, dict)
    and isinstance(orch, dict)
    and s(orch.get("provider"))
    and s(orch.get("model"))
    and s(orch.get("variant"))
    and s(d.get("minimal_profile_model"))
    and strs(d.get("flagship_models"))
    and strs(d.get("allowed_providers"))
    and strs(d.get("thinking_variant_models"))
    and isinstance(smoke, dict)
    and s(smoke.get("provider"))
    and s(smoke.get("model"))
)
sys.exit(0 if ok else 1)
PY
    return $?
  fi
  return 1
}

# _dr_routing_raw <jq-filter> <python-expr-on-d>: _DR_ROUTING_VALUE=value or "".
# Schema-invalid config reads as "" (failure) on both parser paths, so
# _dr_routing_field degrades to the fallback defaults exactly as when the
# file is absent; dr_routing_config_ok is the fail-closed gate.
_dr_routing_raw() {
  local _cfg _v=""
  _cfg="$(dr_routing_config_path)"
  _DR_ROUTING_VALUE=""
  [ -f "$_cfg" ] || return 0
  _dr_routing_schema_ok || return 0
  if command -v jq >/dev/null 2>&1; then
    _v="$(jq -r "$1" "$_cfg" 2>/dev/null)" || _v=""
  elif command -v python3 >/dev/null 2>&1; then
    _v="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$_cfg" "$2" 2>/dev/null)" || _v=""
    [ "$_v" = "None" ] && _v=""
  fi
  _DR_ROUTING_VALUE="$_v"
}

# _dr_routing_field <jq> <py> <fallback>: _DR_ROUTING_VALUE=config value, else
# fallback (+ one-time stderr note). No subshell: callers stay in-process.
_dr_routing_field() {
  _dr_routing_raw "$1" "$2"
  if [ -z "$_DR_ROUTING_VALUE" ]; then
    dr_routing_note_fallback
    _DR_ROUTING_VALUE="$3"
  fi
}

# dr_routing_config_ok: 0 iff routing.json present, parseable, and every
# required field non-empty. Silent (checker owns the error message).
dr_routing_config_ok() {
  _dr_routing_schema_ok || return 1
  _dr_routing_raw '.orchestrator.provider // ""' '(d.get("orchestrator") or {}).get("provider") or ""'
  [ -n "$_DR_ROUTING_VALUE" ] || return 1
  _dr_routing_raw '.orchestrator.model // ""' '(d.get("orchestrator") or {}).get("model") or ""'
  [ -n "$_DR_ROUTING_VALUE" ] || return 1
  _dr_routing_raw '.orchestrator.variant // ""' '(d.get("orchestrator") or {}).get("variant") or ""'
  [ -n "$_DR_ROUTING_VALUE" ] || return 1
  _dr_routing_raw '.minimal_profile_model // ""' 'd.get("minimal_profile_model") or ""'
  [ -n "$_DR_ROUTING_VALUE" ] || return 1
  _dr_routing_raw '(.flagship_models // []) | join(" ")' '" ".join(d.get("flagship_models") or [])'
  [ -n "$_DR_ROUTING_VALUE" ] || return 1
  _dr_routing_raw '(.allowed_providers // []) | join(" ")' '" ".join(d.get("allowed_providers") or [])'
  [ -n "$_DR_ROUTING_VALUE" ] || return 1
  _dr_routing_raw '.smoke.provider // ""' '(d.get("smoke") or {}).get("provider") or ""'
  [ -n "$_DR_ROUTING_VALUE" ] || return 1
  _dr_routing_raw '.smoke.model // ""' '(d.get("smoke") or {}).get("model") or ""'
  [ -n "$_DR_ROUTING_VALUE" ] || return 1
  return 0
}

dr_routing_orchestrator_provider() {
  _dr_routing_field '.orchestrator.provider // ""' '(d.get("orchestrator") or {}).get("provider") or ""' "$_DR_FB_ORCH_PROVIDER"
  printf '%s' "$_DR_ROUTING_VALUE"
}

dr_routing_orchestrator_model_id() {
  _dr_routing_field '.orchestrator.model // ""' '(d.get("orchestrator") or {}).get("model") or ""' "$_DR_FB_ORCH_MODEL"
  printf '%s' "$_DR_ROUTING_VALUE"
}

dr_routing_orchestrator_model() { # full provider/model slug
  local _p _m
  _dr_routing_field '.orchestrator.provider // ""' '(d.get("orchestrator") or {}).get("provider") or ""' "$_DR_FB_ORCH_PROVIDER"
  _p="$_DR_ROUTING_VALUE"
  _dr_routing_field '.orchestrator.model // ""' '(d.get("orchestrator") or {}).get("model") or ""' "$_DR_FB_ORCH_MODEL"
  _m="$_DR_ROUTING_VALUE"
  printf '%s/%s' "$_p" "$_m"
}

dr_routing_orchestrator_variant() {
  _dr_routing_field '.orchestrator.variant // ""' '(d.get("orchestrator") or {}).get("variant") or ""' "$_DR_FB_ORCH_VARIANT"
  printf '%s' "$_DR_ROUTING_VALUE"
}

dr_routing_minimal_profile_model() {
  _dr_routing_field '.minimal_profile_model // ""' 'd.get("minimal_profile_model") or ""' "$_DR_FB_MINIMAL_MODEL"
  printf '%s' "$_DR_ROUTING_VALUE"
}

dr_routing_flagship_models() { # space-separated case-insensitive patterns
  _dr_routing_field '(.flagship_models // []) | join(" ")' '" ".join(d.get("flagship_models") or [])' "$_DR_FB_FLAGSHIP_MODELS"
  printf '%s' "$_DR_ROUTING_VALUE"
}

dr_routing_allowed_providers() { # space-separated provider ids
  _dr_routing_field '(.allowed_providers // []) | join(" ")' '" ".join(d.get("allowed_providers") or [])' "$_DR_FB_ALLOWED_PROVIDERS"
  printf '%s' "$_DR_ROUTING_VALUE"
}

dr_routing_thinking_variant_models() { # space-separated model patterns requiring the thinking variant
  _dr_routing_field '(.thinking_variant_models // []) | join(" ")' '" ".join(d.get("thinking_variant_models") or [])' "$_DR_FB_THINKING_VARIANT_MODELS"
  printf '%s' "$_DR_ROUTING_VALUE"
}

dr_routing_smoke_model() { # full provider/model of the free smoke exception
  local _p _m
  _dr_routing_field '.smoke.provider // ""' '(d.get("smoke") or {}).get("provider") or ""' "$_DR_FB_SMOKE_PROVIDER"
  _p="$_DR_ROUTING_VALUE"
  _dr_routing_field '.smoke.model // ""' '(d.get("smoke") or {}).get("model") or ""' "$_DR_FB_SMOKE_MODEL"
  _m="$_DR_ROUTING_VALUE"
  printf '%s/%s' "$_p" "$_m"
}

# dr_model_shape_ok <prefix> <guard|exec|remote> <lane> <model>
dr_model_shape_ok() {
  local _p="$1" _style="$2" _lane="$3" _m="$4"
  if [ -z "$_m" ]; then
    case "$_style" in
      remote) echo "$_p --model needs providerID/id (got '$_m')" >&2 ;;
      *) echo "$_p lane $_lane has no model" >&2 ;;
    esac
    return 64
  fi
  case "$_m" in
    */*) ;;
    *)
      case "$_style" in
        remote) echo "$_p --model needs providerID/id (got '$_m')" >&2 ;;
        guard) echo "$_p lane model must be provider/model: $_m" >&2 ;;
        *) echo "$_p model must be provider/model: $_m" >&2 ;;
      esac
      return 64 ;;
  esac
  case "$_m" in
    *'#'*)
      case "$_style" in
        remote) echo "$_p model must not contain #variant (got '$_m')" >&2 ;;
        guard) echo "$_p lane model must not contain #variant: $_m" >&2 ;;
        *) echo "$_p model string must not contain #variant: $_m" >&2 ;;
      esac
      return 64 ;;
  esac
  return 0
}

# dr_model_provider_ok <prefix> <guard|exec|remote> <model> <custom-providers-csv>
# Allowlist + free-smoke exception read from routing.json (fallback mirrors
# routing.json when the file is unavailable; see routing section above).
dr_model_provider_ok() {
  local _p="$1" _style="$2" _m="$3" _custom="$4" _prov _allowed _smoke _smoke_prov
  _dr_routing_field '.smoke.provider // ""' '(d.get("smoke") or {}).get("provider") or ""' "$_DR_FB_SMOKE_PROVIDER"
  _smoke_prov="$_DR_ROUTING_VALUE"
  _dr_routing_field '.smoke.model // ""' '(d.get("smoke") or {}).get("model") or ""' "$_DR_FB_SMOKE_MODEL"
  _smoke="$_smoke_prov/$_DR_ROUTING_VALUE"
  case "$_m" in
    "$_smoke") return 0 ;;
  esac
  _prov="${_m%%/*}"
  _dr_routing_field '(.allowed_providers // []) | join(" ")' '" ".join(d.get("allowed_providers") or [])' "$_DR_FB_ALLOWED_PROVIDERS"
  for _allowed in $_DR_ROUTING_VALUE; do
    [ "$_prov" = "$_allowed" ] && return 0
  done
  if [ "$_prov" = "$_smoke_prov" ]; then
    case "$_style" in
      remote) echo "$_p only the free Zen model is allowed (got '$_m')" >&2 ;;
      *) echo "$_p only the free Zen model is allowed: $_m" >&2 ;;
    esac
    return 64
  fi
  case ",$_custom," in
    *",${_prov},"*|*",${_m},"*) return 0 ;;
  esac
  case "$_style" in
    remote) echo "$_p unsupported model provider (got '$_m')" >&2 ;;
    *) echo "$_p unsupported model provider: $_m" >&2 ;;
  esac
  return 64
}

# dr_agent_ok <prefix> <guard|exec> <lane> <agent>
dr_agent_ok() {
  case "$4" in
    build|plan) return 0 ;;
  esac
  case "$2" in
    guard) echo "$1 lane $3 has bad agent: $4" >&2 ;;
    *) echo "$1 agent must be build or plan: $4" >&2 ;;
  esac
  return 64
}

# dr_variant_hash_ok <prefix> <variant> (exec only; guard/remote never checked)
dr_variant_hash_ok() {
  case "$2" in
    *'#'*) echo "$1 variant must not contain #: $2" >&2; return 64 ;;
  esac
  return 0
}

# dr_tsv_safe_ok <prefix> <lane> <model> <variant> (exec only)
dr_tsv_safe_ok() {
  local _p="$1" _name _v
  for _name in lane model variant; do
    case "$_name" in
      lane) _v="$2" ;;
      model) _v="$3" ;;
      *) _v="$4" ;;
    esac
    if [[ "$_v" == *[[:cntrl:]]* ]] || [[ "$_v" == *[[:space:]]* ]]; then
      echo "$_p refusing $_name with whitespace or control characters" >&2
      return 64
    fi
  done
  return 0
}

# dr_task_class_ok <prefix> <task-class>
dr_task_class_ok() {
  case "$2" in
    build|fix|config|vendor|docs|ci|test|research|review|platform|architecture|planning|design|unknown) return 0 ;;
    *) echo "$1 --task-class must be one of build|fix|config|vendor|docs|ci|test|research|review|platform|architecture|planning|design|unknown: $2" >&2; return 64 ;;
  esac
}

# dr_review_lane_ok <prefix> <guard|exec> <lane> <task-class>
dr_review_lane_ok() {
  case "$3" in
    review|review-*)
      [ "$4" = "review" ] && return 0
      case "$2" in
        exec) echo "$1 refusing review lane without --task-class review (lane=$3 task_class=$4): review runs need --task-class review" >&2 ;;
        *) echo "$1 refusing review lane without --task-class review (lane=$3 task_class=$4)" >&2 ;;
      esac
      return 64 ;;
  esac
  return 0
}

# dr_review_class_ok <prefix> <lane> <task-class>
dr_review_class_ok() {
  [ "$3" = "review" ] || return 0
  case "$2" in
    review|review-*) return 0 ;;
    *) echo "$1 refusing --task-class review on non-review lane (lane=$2): use --lane review (or review-fallback) with --task-class review" >&2; return 64 ;;
  esac
}

# dr_designer_tester_ok <prefix> <lane> <task-class>
dr_designer_tester_ok() {
  local _p="$1" _lane="$2" _tc="$3"
  case "$_lane" in
    designer|designer-*)
      [ "$_tc" = "design" ] || { echo "$_p refusing designer lane without --task-class design (lane=$_lane task_class=$_tc)" >&2; return 64; } ;;
    tester|tester-*)
      [ "$_tc" = "test" ] || { echo "$_p refusing tester lane without --task-class test (lane=$_lane task_class=$_tc)" >&2; return 64; } ;;
  esac
  case "$_tc" in
    design)
      case "$_lane" in
        designer|designer-*) ;;
        *) echo "$_p refusing --task-class design on non-designer lane (lane=$_lane): use --lane designer with --task-class design" >&2; return 64 ;;
      esac ;;
    test)
      case "$_lane" in
        tester|tester-*) ;;
        *) echo "$_p refusing --task-class test on non-tester lane (lane=$_lane): use --lane tester with --task-class test" >&2; return 64 ;;
      esac ;;
  esac
  return 0
}

# dr_reason_cntrl_ok <prefix> <architect-reason>
dr_reason_cntrl_ok() {
  if [[ "$2" == *[[:cntrl:]]* ]]; then
    echo "$1 refusing flagship reason with control characters or newline" >&2
    return 64
  fi
  return 0
}

# dr_needs_reason <lane> <model>: prints 1 when architect lane or the
# resolved model contains a flagship pattern from routing.json
# flagship_models (case-insensitive substring), else 0.
dr_needs_reason() {
  local _lower _pat _pats _pat_lower
  _lower="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"
  _dr_routing_field '(.flagship_models // []) | join(" ")' '" ".join(d.get("flagship_models") or [])' "$_DR_FB_FLAGSHIP_MODELS"
  _pats="$_DR_ROUTING_VALUE"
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

# dr_flagship_class_ok <prefix> <needs-reason-1|0> <task-class>
dr_flagship_class_ok() {
  [ "$2" = "1" ] || return 0
  case "$3" in
    architecture|planning|unknown) return 0 ;;
    *) echo "$1 --task-class must be architecture|planning|unknown for flagship/architect dispatch (got: $3)" >&2; return 64 ;;
  esac
}

# dr_model_family <model>: THE single model-family taxonomy (audit-p0 G1
# fix): keyword table first (moved here from check-model-routing.sh family()),
# prefix fallback for unmapped models = the former dr_model_family prefix
# rule (first dash-token of the id after the last '/', lowercased).
# Keyword match is a substring match on the whole lowercased model string,
# in check-model-routing.sh's historical order. Examples: claude* ->
# anthropic, gemini* -> google, kimi* -> moonshot, step-5* -> stepfun.
# Sourced by pr-merge.sh, check-pr-provenance.sh and check-model-routing.sh;
# no other family function may exist in scripts/*.sh.
dr_model_family() {
  local _m="${1:-}" _lower _id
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

# dr_reason_presence_ok <prefix> <guard|exec|remote> <needs> <reason> <lane> <model>
dr_reason_presence_ok() {
  local _p="$1" _style="$2" _needs="$3" _reason="$4" _lane="$5" _m="$6"
  local _trimmed="${_reason//[[:space:]]/}"
  if [ "$_needs" = "1" ] && [ -z "$_trimmed" ]; then
    case "$_style" in
      remote) echo "$_p refusing flagship/architect dispatch without --architect-reason/--flagship-reason: name the build blocker" >&2 ;;
      *) echo "$_p refusing flagship dispatch without --architect-reason/--flagship-reason: name the build blocker build cannot solve (use --lane build first)" >&2 ;;
    esac
    return 64
  fi
  if [ "$_needs" = "0" ] && [ -n "$_trimmed" ]; then
    case "$_style" in
      remote) echo "$_p refusing --architect-reason/--flagship-reason on non-flagship run (lane=$_lane model=$_m)" >&2 ;;
      *) echo "$_p refusing --architect-reason/--flagship-reason on non-flagship run (lane=$_lane model=$_m): reason only for architect lane or a flagship model (routing.json flagship_models)" >&2 ;;
    esac
    return 64
  fi
  return 0
}
