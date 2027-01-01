#!/usr/bin/env bash
# shellcheck shell=bash
# dispatch-rules.sh - shared dispatch validations for dispatch-guard.sh
# and opencode-exec.sh. Sourced only: function definitions, no exec side
# effects. Each check prints "<prefix> <msg>" to stderr and returns 64 on
# refusal; the caller decides how to exit (guard fail() and exec die() exit
# 64). Callers invoke the checks in their historical order, so
# multi-failure precedence is unchanged.
#
# Intentional differences (copies had diverged; each caller keeps its own):
#   caller  difference                                                        why
#   guard   no variant '#' check, no TSV whitespace check on lane/model/     guard never used variant; its
#           variant                                                           PASS line carries no TSV row
#   exec    variant '#' check + lane/model/variant TSV whitespace/cntrl      exec writes the TSV log/last-run,
#           check (dr_variant_hash_ok/dr_tsv_safe_ok, exec-only)              so columns must be tab-safe
#   exec    review-lane refusal message carries ": review runs need          scoped-review protocol owned by
#           --task-class review" suffix; Scope: check stays in exec         exec (interleaved, see caller)
#   guard/  agent check position differs: guard after model shape, exec      historical order preserved by the
#   exec    before it (dr_agent_ok is a separate call in each caller)        call sites, not unified here

# --- Routing config: routing.json (repo root) is the ONLY home ----------
# Orchestrator slug, verified-minimal model, flagship patterns, allowed
# providers, thinking-variant models and the free smoke exception live ONLY
# in routing.json (required non-empty arrays: flagship_models,
# allowed_providers, thinking_variant_models). Read order: jq if present,
# else python3; one parser call loads and validates everything.
# There is NO built-in fallback: missing/malformed config makes getters
# return empty and dr_routing_config_ok fail (the fail-closed gate;
# scripts/check-model-routing.sh FAILs). routing.json ships in-repo, so a
# missing config is a broken install, which the checker catches. Callers
# degrade fail-closed on empty values: provider checks refuse (empty
# allowlist/smoke match nothing), dr_needs_reason with an empty flagship
# list triggers only for architect lanes (documented tradeoff),
# opencode-exec exports empty orchestrator vars (downstream pr-create
# treats empty env as unset). ROUTING_JSON env overrides the path (test
# seam). Config path derives from this file's dir (scripts/../).
#
# Cache: schema-validated and loaded ONCE per shell process, keyed by the
# resolved config path (_DR_CFG_LOADED_PATH / _DR_ROUTING_SCHEMA_OK
# sentinel). Later getters -- including command-substitution subshells
# inheriting the cache -- spawn no parser and skip revalidation. Mutating
# the config at the same path mid-process is NOT seen; tests that mutate
# config run each case in a fresh subshell/process.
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

# _dr_routing_raw <jq-filter> <python-expr>: compatibility shim for
# pr-create.sh (orchestrator fields only): _DR_ROUTING_VALUE is the cached
# field for the known filters, else "" (schema-invalid reads as "").
_dr_routing_raw() {
  _dr_routing_load
  _DR_ROUTING_VALUE=""
  case "$1" in
    '.orchestrator.provider // ""') _DR_ROUTING_VALUE="$_DR_CFG_ORCH_PROVIDER" ;;
    '.orchestrator.model // ""') _DR_ROUTING_VALUE="$_DR_CFG_ORCH_MODEL" ;;
    '.orchestrator.variant // ""') _DR_ROUTING_VALUE="$_DR_CFG_ORCH_VARIANT" ;;
    '.minimal_profile_model // ""') _DR_ROUTING_VALUE="$_DR_CFG_MINIMAL_MODEL" ;;
    '(.flagship_models // []) | join(" ")') _DR_ROUTING_VALUE="$_DR_CFG_FLAGSHIP_MODELS" ;;
    '(.allowed_providers // []) | join(" ")') _DR_ROUTING_VALUE="$_DR_CFG_ALLOWED_PROVIDERS" ;;
    '(.thinking_variant_models // []) | join(" ")') _DR_ROUTING_VALUE="$_DR_CFG_THINKING_VARIANT_MODELS" ;;
    '.smoke.provider // ""') _DR_ROUTING_VALUE="$_DR_CFG_SMOKE_PROVIDER" ;;
    '.smoke.model // ""') _DR_ROUTING_VALUE="$_DR_CFG_SMOKE_MODEL" ;;
  esac
  return 0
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

# dr_model_shape_ok <prefix> <guard|exec> <lane> <model>
dr_model_shape_ok() {
  local _p="$1" _style="$2" _lane="$3" _m="$4"
  if [ -z "$_m" ]; then
    case "$_style" in
      *) echo "$_p lane $_lane has no model" >&2 ;;
    esac
    return 64
  fi
  case "$_m" in
    */*) ;;
    *)
      case "$_style" in
        guard) echo "$_p lane model must be provider/model: $_m" >&2 ;;
        *) echo "$_p model must be provider/model: $_m" >&2 ;;
      esac
      return 64 ;;
  esac
  case "$_m" in
    *'#'*)
      case "$_style" in
        guard) echo "$_p lane model must not contain #variant: $_m" >&2 ;;
        *) echo "$_p model string must not contain #variant: $_m" >&2 ;;
      esac
      return 64 ;;
  esac
  return 0
}

# dr_model_provider_ok <prefix> <model> <custom-providers-csv>
# Allowlist + free-smoke exception read from routing.json (cached; missing
# config = empty allowlist/smoke, so every provider refuses except an
# explicit custom entry -- fail-closed; see routing section above).
dr_model_provider_ok() {
  local _p="$1" _m="$2" _custom="$3" _prov _allowed _smoke _smoke_prov
  _dr_routing_load
  _smoke_prov="$_DR_CFG_SMOKE_PROVIDER"
  _smoke=""
  if [ -n "$_smoke_prov" ] && [ -n "$_DR_CFG_SMOKE_MODEL" ]; then
    _smoke="$_smoke_prov/$_DR_CFG_SMOKE_MODEL"
  fi
  if [ -n "$_smoke" ] && [ "$_m" = "$_smoke" ]; then
    return 0
  fi
  _prov="${_m%%/*}"
  for _allowed in $_DR_CFG_ALLOWED_PROVIDERS; do
    [ "$_prov" = "$_allowed" ] && return 0
  done
  if [ "$_prov" = "$_smoke_prov" ]; then
    echo "$_p only the free Zen model is allowed: $_m" >&2
    return 64
  fi
  case ",$_custom," in
    *",${_prov},"*|*",${_m},"*) return 0 ;;
  esac
  echo "$_p unsupported model provider: $_m" >&2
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

# dr_variant_hash_ok <prefix> <variant> (exec only; guard never checked)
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
# Sourced by pr-merge.sh and check-model-routing.sh;
# no other family function may exist in scripts/*.sh.
dr_model_family() {
  local _m="${1:-}" _lower _id
  # Normalize the pr-merge '(unverified)' stamp suffix (deerflow-port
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

# dr_reason_presence_ok <prefix> <needs> <reason> <lane> <model>
dr_reason_presence_ok() {
  local _p="$1" _needs="$2" _reason="$3" _lane="$4" _m="$5"
  local _trimmed="${_reason//[[:space:]]/}"
  if [ "$_needs" = "1" ] && [ -z "$_trimmed" ]; then
    echo "$_p refusing flagship dispatch without --architect-reason/--flagship-reason: name the build blocker build cannot solve (use --lane build first)" >&2
    return 64
  fi
  if [ "$_needs" = "0" ] && [ -n "$_trimmed" ]; then
    echo "$_p refusing --architect-reason/--flagship-reason on non-flagship run (lane=$_lane model=$_m): reason only for architect lane or a flagship model (routing.json flagship_models)" >&2
    return 64
  fi
  return 0
}

# Footer/builder/state helpers (v1 step 8a: moved here from the deleted
# scope libraries; only the stamp parsing survives, scope gates do not).
role_scope_test_overrides_ok() { [ "${ROLE_SCOPE_ALLOW_TESTS:-}" = "1" ]; }
role_state_dir() { # <default>: OPENCODE_EXEC_STATE only under test overrides, else default
  if role_scope_test_overrides_ok && [ -n "${OPENCODE_EXEC_STATE:-}" ]; then printf '%s' "$OPENCODE_EXEC_STATE"; else printf '%s' "$1"; fi
}
footer_has_duplicates() { # stdin=PR body: 0 when a Builder/Role/Ticket/Reviewer line repeats
  awk '
    /^## Agents & models/ { infooter=1; next }
    infooter && /^## / { exit }
    infooter && /^- (Builder|Role|Ticket|Reviewer):/ { n[$2]++ }
    END { for (k in n) if (n[k] > 1) exit 0; exit 1 }
  '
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
role_name_ok() { case "${1:-}" in build|designer|tester) return 0 ;; *) return 1 ;; esac; }
role_lane_to_role() { # <lane>: designer*/tester* map to their editing role; else build
  case "${1:-}" in designer|designer-*) printf 'designer\n' ;; tester|tester-*) printf 'tester\n' ;; *) printf 'build\n' ;; esac
}
builder_is_dsh() { # <builder value>: 0 when "dsh / orchestrator / <model>", model non-empty
  local _bid="$1" _bid_rest="" _bid_trim=""
  case "$_bid" in
    "dsh / orchestrator / "*)
      _bid_rest="${_bid#dsh / orchestrator / }"
      [ -n "$_bid_rest" ] || return 1
      _bid_trim="$(printf '%s' "$_bid_rest" | tr -d '[:space:]')"
      [ -n "$_bid_trim" ] || return 1
      case "$_bid_rest" in *unknown*|*UNKNOWN*|*"none yet"*|*"None yet"*|*"not recorded"*) return 1 ;; esac
      return 0 ;;
  esac
  return 1
}
builder_ok_opencode() { # <builder value>: lane label "opencode / <agent> / <model>"
  local _boo="$1" _boo_rest="" _boo_agent="" _boo_model=""
  case "$_boo" in ""|*"unknown"*|*"UNKNOWN"*|*"none yet"*|*"None yet"*|*"not recorded"*|*"orchestrator"*) return 1 ;; esac
  case "$_boo" in
    "opencode / "*)
      _boo_rest="${_boo#opencode / }"
      case "$_boo_rest" in
        *" / "*) _boo_agent="${_boo_rest%% / *}"; _boo_model="${_boo_rest#* / }"; [ -n "$_boo_agent" ] && [ -n "$_boo_model" ] && return 0; return 1 ;;
        *) return 1 ;;
      esac ;;
    *) return 1 ;;
  esac
}
builder_ok() { builder_is_dsh "$1" && return 0; builder_ok_opencode "$1"; } # dsh form is stamp-valid here (scope gate deleted step 8a)
log_has_ticket_row() { # <log> <ticket> (ledger-lib index-first when sourced, else awk scan)
  local _log="${1:-}" _t="${2:-}"; [ -n "$_t" ] || return 1
  if command -v ledger_has_ticket >/dev/null 2>&1; then ledger_has_ticket "$_log" "$_t"; return $?; fi
  [ -f "$_log" ] || return 1
  awk -F'\t' -v t="$_t" 'NR==1 && $1=="ts_epoch" {next} $7==t {found=1} END {exit !found}' "$_log"
}
log_latest_role_lane_ok() { # <log> <ticket> <role>
  local _log="${1:-}" _t="${2:-}" _r="${3:-}"; [ -n "$_t" ] || return 1
  case "$_r" in build|designer|tester) ;; *) return 1 ;; esac
  if command -v ledger_latest_role_lane_ok >/dev/null 2>&1; then ledger_latest_role_lane_ok "$_log" "$_t" "$_r"; return $?; fi
  [ -f "$_log" ] || return 1
  awk -F'\t' -v t="$_t" -v r="$_r" 'NR==1 && $1=="ts_epoch" {next} $7!=t {next} $3~/^designer(-|$)/ {last="designer"} $3~/^tester(-|$)/ {last="tester"} $3=="build"||$3=="build-fallback" {last="build"} END {exit !(last==r)}' "$_log"
}
log_has_role_lane() { # <log> <ticket> <role>
  local _log="${1:-}" _t="${2:-}" _r="${3:-}"; [ -n "$_t" ] || return 1
  case "$_r" in build|designer|tester) ;; *) return 1 ;; esac
  if command -v ledger_has_role_lane >/dev/null 2>&1; then ledger_has_role_lane "$_log" "$_t" "$_r"; return $?; fi
  [ -f "$_log" ] || return 1
  awk -F'\t' -v t="$_t" -v r="$_r" 'NR==1 && $1=="ts_epoch" {next} $7!=t {next} (r=="designer" && $3~/^designer(-|$)/) || (r=="tester" && $3~/^tester(-|$)/) || (r=="build" && ($3=="build"||$3=="build-fallback")) {found=1} END {exit !found}' "$_log"
}
